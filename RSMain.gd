# ================== #
#      RSMain.gd     #
# ================== #
# Singleton "RS"

extends Control
class_name RSMain

@onready var debug_view: Control = %debug_view

var globals := RSGlobals.new()
var settings := RSSettings.new()
static var _log: TwitchLogger = TwitchLogger.new(&"RSMain")

# Modules
@onready var mouse_tracker: RSMouseTracker = %RSMouseTracker
@onready var mouse_pass: Node = %RSMousePass
@onready var loader: RSLoader = %RSLoader
@onready var user_mng: RSUserMng = %RSUserMng
@onready var twitcher: RSTwitcher = %RSTwitcher
@onready var buffered_http_client: BufferedHTTPClient = %BufferedHTTPClient
@onready var no_obs_ws: NoOBSWS = %NoOBSWS
@onready var shoutout_mng: RSShoutoutMng = %RSShoutoutMng
@onready var custom: RSCustom = %RSCustom
@onready var vetting: RSVetting = %RSVetting
@onready var display: RSDisplay = %RSDisplay
@onready var summary_mng: RSSummaryMng = %RSSummaryMng
# Created in code (not a scene node): the durable cheer feed from the nivek relay.
var nivek_relay: RSNivekRelay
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
# Goal unlock effects ("chaos" bundle / celebration) and the top contributor
# thank-you, hooked to RSGoalBar.unlock_moment (RSGoalUnlock).
var goal_unlock: RSGoalUnlock
# Opt-in diagnostics upload (RSDiagnostics). Created in start_everything(); it
# sends nothing unless RSSettings.share_diagnostics_enabled is on: once from
# _start_sources(), or from the config window's "Send diagnostics" button.
var diagnostics: RSDiagnostics

# Control nodes
@onready var btn_floating_menu: RSFloatingMenu = %btn_floating_menu
@onready var manadono_snow: ColorRect = %manadono_snow

# Panels
@onready var pnl_notifications: PanelContainer = %pnl_notifications
@onready var pnl_chat: RSPnlChat = %pnl_chat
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
	pnl_chat,
	pnl_settings,
	pnl_summary,
]


## Launch finished: scene tree and config window up. Twitch, the relay and the
## event consumers are NOT started yet (that is overlay_activated, below).
signal all_started

# ============================ STARTUP RULE ====================================
# On launch the scene tree loads and only the config window is visible, but
# nothing that receives events or opens a connection is started: no nivek relay,
# no Twitch EventSub/chat, no event consumers (custom, slots, goal bar, goal
# unlock, summary, shoutouts). The config window's "Connect with Twitch" only
# signs in (RSTwitcher.authorize). The main window is kept off screen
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
	ui_elements.append(%split_chat)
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

	# Twitch (twitcher.start) and the relay (nivek_relay.start) are NOT started
	# here: see the STARTUP RULE notes and _start_sources(). The relay node exists
	# from launch so the config window can show its token status.
	nivek_relay = RSNivekRelay.new()
	nivek_relay.name = &"RSNivekRelay"
	add_child(nivek_relay)
	# Opens nothing until a report is sent (toggle on: at Start, or the button).
	diagnostics = RSDiagnostics.new()
	diagnostics.name = &"RSDiagnostics"
	add_child(diagnostics)
	user_mng.start()
	# Split out of RSCustom. Created before custom.start() so its forwarders
	# always resolve. custom / slots / roulette / goal_bar / goal_unlock are started with the
	# sources in _start_sources(); cheer, hydration and thanks only load assets / log here.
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
	goal_bar = RSGoalBar.new()
	goal_bar.name = &"RSGoalBar"
	$Modules.add_child(goal_bar)
	goal_unlock = RSGoalUnlock.new()
	goal_unlock.name = &"RSGoalUnlock"
	$Modules.add_child(goal_unlock)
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
# user starts the overlay (never at launch). Same order as the old boot path:
# Twitch, then the relay before the cheer, redemption and follow consumers
# (custom, summary_mng) bind, so cheer_source() / redemption_source() resolve
# to it when it is configured. Follows, subs, gift batches, resubs and raids go
# through their routers (wired here, before RSCustom and RSSummaryMng bind to
# RS.followed / RS.subscribed / RS.raided). The relay's identity hook is wired
# before it connects, so the first ready frame can fill a blank broadcaster.
func _start_sources() -> void:
	twitcher.start()
	if not nivek_relay.broadcaster_identity_received.is_connected(apply_relay_identity):
		nivek_relay.broadcaster_identity_received.connect(apply_relay_identity)
	nivek_relay.start()
	_wire_follow_router()
	_wire_sub_raid_router()
	custom.start()
	slots.start()
	roulette.start()
	goal_bar.start()
	goal_unlock.start()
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


# The signal source for cheer events: the nivek relay when it is configured
# (durable replay), otherwise the direct-Twitch path. Both expose
# `cheered(RSTwitchEventData)`, so exactly one delivers and consumers bind to it.
func cheer_source() -> Object:
	if nivek_relay and nivek_relay.is_enabled():
		return nivek_relay
	return twitcher


## The signal source for channel-point redemptions, same rule as cheer_source():
## the nivek relay when it is configured, otherwise the direct-Twitch path. Both
## expose `channel_points_redeemed(RSTwitchEventData)`, so exactly one delivers
## and consumers (RSCustom, RSSummaryMng) bind to it.
func redemption_source() -> Object:
	if nivek_relay and nivek_relay.is_enabled():
		return nivek_relay
	return twitcher


## Follows: the nivek relay when it owns them right now, otherwise Twitcher.
## The relay owns follows only while it is configured, connected and caught up
## ("ready"), and nivek's latest enabled_subscription_types (ready frame, or a
## live `subscriptions` frame that added or revoked types) lists
## channel.follow (RSNivekRelay.handles_follows). An older nivek without the
## field, a scope nivek lacks (403 on subscription creation), the relay down,
## or before ready: Twitcher. Subs, gift batches, resubs and raids are routed
## the same way, per kind (sub_raid_source).
func follow_source() -> Object:
	if nivek_relay != null and nivek_relay.handles_follows():
		return nivek_relay
	return twitcher


## Follows from whichever source owns them when the event arrives
## (follow_source()), each follow once. RSCustom binds here, never to
## RSTwitcher.followed or RSNivekRelay.followed directly. Both sources stay
## wired (_wire_follow_router) and the other source's copy is dropped
## (follow_dropped), so the relay coming up or going down mid-stream needs no
## rebind. Around an ownership switch both sources can deliver the same
## follow; _route_follow pairs the two copies (follow_dedupe_key) so it is
## shown once and not lost.
signal followed(data: RSTwitchEventData)

## Follows passed on, per source of the copy passed on (read by the smoke test).
var follow_routed := {"twitch": 0, "relay": 0}
## Follows dropped because the other source owned follows, per source.
var follow_dropped := {"twitch": 0, "relay": 0}
## Follows dropped because the other source already passed the same follow on
## (cross-source dedupe), per source of the copy that was dropped.
var follow_cross_dupes := {"twitch": 0, "relay": 0}
## Follows passed on from the non-owner because the other source's copy of the
## same follow had been dropped and never passed on (the relay's replayed
## backlog, or ownership moved without a handover), per source of the copy
## passed on.
var follow_rescued := {"twitch": 0, "relay": 0}
## Copies dropped while the other source owned follows, passed on when follows
## moved to their source (_hand_over_follows), per source.
var follow_handed_over := {"twitch": 0, "relay": 0}
## Follows where the relay owned follows and its copy was replayed or stale
## (RSCustom.follow_stale_reason), so Twitcher's waiting copy of the same
## follow was passed on instead (_route_follow; also counted in
## follow_routed["twitch"]).
var follow_swapped: int = 0

## How long one source's copy of a follow can pair with the other source's
## copy. nivek flushes what arrived during the replay right after "ready", and
## Twitcher's copy of the same follow is seconds apart, so 60 s is ample.
const FOLLOW_DEDUPE_WINDOW_MS := 60_000
## Cap on remembered follows (a follow-bot wave): oldest dropped first.
const FOLLOW_DEDUPE_MAX := 512
# Recent follows not yet paired with the other source's copy, oldest first:
# {key: String, src: "twitch" / "relay", t: int (ticks ms, arrival),
# delivered: bool (passed on, or false: dropped, or refused below),
# data: RSTwitchEventData, backlog: bool (a replayed relay copy: never handed
# over), refused: bool (the relay owner's replayed or stale copy, passed on
# but refused by RSCustom, so Twitcher's later copy is passed on instead)}.
var _follow_recent: Array[Dictionary] = []
# The owner ("twitch" / "relay") of follows as the router last saw it
# (_sync_follow_owner); "" before the first look. A change hands follows over.
var _follow_owner_seen := ""


# Connects both sources' followed to the router, once (idempotent). Called
# from _start_sources, never at launch.
func _wire_follow_router() -> void:
	if twitcher != null and not twitcher.followed.is_connected(_on_twitch_followed):
		twitcher.followed.connect(_on_twitch_followed)
	if nivek_relay != null:
		if not nivek_relay.followed.is_connected(_on_relay_followed):
			nivek_relay.followed.connect(_on_relay_followed)
		# Ownership moves when the relay connects, closes, gets ready or a
		# `subscriptions` frame changes the set: hand follows over right then
		# (_route_follow also checks before every follow, for a change that
		# came without a signal, e.g. the device token cleared in settings).
		if not nivek_relay.status_changed.is_connected(_sync_follow_owner):
			nivek_relay.status_changed.connect(_sync_follow_owner)
		if not nivek_relay.enabled_subscription_types_changed.is_connected(_on_relay_subscription_types_changed):
			nivek_relay.enabled_subscription_types_changed.connect(_on_relay_subscription_types_changed)
	_sync_follow_owner()


func _on_relay_subscription_types_changed(_types: PackedStringArray) -> void:
	_sync_follow_owner()


func _on_twitch_followed(data: RSTwitchEventData) -> void:
	_route_follow(data, twitcher)


func _on_relay_followed(data: RSTwitchEventData) -> void:
	_route_follow(data, nivek_relay)


# Passes `data` on only when `source` owns follows right now and the other
# source has not already passed the same follow on. Debug log only (a
# follow-bot wave would flood info), no names.
#
# Cross-source dedupe (Twitcher copies carry no relay_event_id, so the id
# dedupe in RSCustom can't see them): every copy pairs with the oldest
# unpaired copy of the same follow (follow_dedupe_key: user and Twitch's
# followed_at, so two follows never share a key) from the OTHER source seen in
# the last FOLLOW_DEDUPE_WINDOW_MS, and that entry is used up:
# - The paired copy was passed on: this one is dropped (follow_cross_dupes).
# - It was dropped and never passed on (the other source was not the owner,
#   or it was the relay's replayed backlog, which arrives before "ready" while
#   Twitcher owns follows): this one is passed on, owner or not, so a follow
#   both sources saw is never lost. Passed on as non-owner it counts as
#   follow_rescued (Twitcher's copy after ready pairing with the relay's
#   backlog copy, or ownership moved without a handover), and a relay copy is
#   swapped for Twitcher's (a relay copy may be replayed or stale, which
#   RSCustom refuses to alert on).
# - The relay owns follows and its copy pairs with Twitcher's waiting copy:
#   the relay copy is passed on, unless RSCustom would refuse it (replayed or
#   stale), then Twitcher's live copy is (follow_swapped, _twitch_copy_for).
# - The relay owns follows and its replayed or stale copy comes first (no
#   pair): passed on (RSCustom records its id and refuses it) but remembered
#   as not delivered, so Twitcher's later copy pairs with it and is passed on
#   (follow_rescued twitch; the reverse of the case above).
# - No pair:the owner's copy is passed on, the other one dropped
#   (follow_dropped); either is remembered, and a dropped one is passed on if
#   follows move to its source inside the window and the other source never
#   delivered it (_hand_over_follows).
func _route_follow(data: RSTwitchEventData, source: Object) -> void:
	_sync_follow_owner()
	var src := "relay" if source == nivek_relay else "twitch"
	var owner: bool = follow_source() == source
	var key := follow_dedupe_key(data)
	var paired := _take_follow_pair(key, src)
	if paired.get("delivered", false):
		follow_cross_dupes[src] += 1
		_log.d("follow from %s dropped: the other source already passed it on" % src)
		return
	if not owner and paired.is_empty():
		_remember_follow(key, src, data, false)
		follow_dropped[src] += 1
		_log.d("follow from %s dropped: follows are handled by the other source" % src)
		return
	if not owner:
		if src == "relay":
			data = paired["data"] # Twitcher's copy: never replayed or stale
			src = "twitch"
		follow_rescued[src] += 1
		_log.d("follow from %s passed on: the other source's copy was dropped" % src)
		if paired.get("refused", false):
			# Paired with the relay owner's replayed or stale copy that RSCustom
			# refused (below). Twitcher's copy is the alert; remembered as
			# delivered so another relay copy of this follow inside the window
			# (a new envelope id follow_seen can't catch) pairs with it and is
			# dropped. It keeps no relay id: the refused copy's id is already in
			# follow_seen, and carrying it would make RSCustom refuse this one.
			_remember_follow(key, src, data, true)
	elif paired.is_empty() and src == "relay" and not RSCustom.follow_stale_reason(data).is_empty():
		# The relay owns follows and its replayed or stale copy arrived before
		# Twitcher's copy. RSCustom refuses it (live-only alert rule) but still
		# records its envelope id (follow_seen), so it is passed on; remembered
		# as NOT delivered, so Twitcher's live copy, arriving next as
		# non-owner, pairs with it and is passed on instead of being dropped as
		# a duplicate (one alert, never none). `refused` marks the entry for
		# that pairing; it is never handed over (already passed on once).
		_remember_follow(key, src, data, false, true)
	elif paired.is_empty():
		_remember_follow(key, src, data, true)
	elif src == "relay" and not RSCustom.follow_stale_reason(data).is_empty():
		# The relay owns follows, its copy pairs with Twitcher's waiting copy
		# (dropped as non-owner), but RSCustom would refuse the relay copy
		# (replayed or stale: the live-only alert rule), losing the alert for a
		# follow Twitcher saw live. Twitcher's copy is passed on instead.
		data = _twitch_copy_for(paired["data"], data)
		src = "twitch"
		follow_swapped += 1
		_log.d("follow from relay replayed or stale: passed on Twitcher's waiting copy instead")
		# Remembered as delivered, so another relay copy of this follow inside
		# the window pairs with it and is dropped instead of alerting again.
		_remember_follow(key, src, data, true)
	follow_routed[src] += 1
	followed.emit(data)


# Twitcher's waiting copy of a follow, passed on in place of a replayed or
# stale relay copy (_route_follow). It carries the relay copy's envelope id
# (and seq, for the log), so RSCustom.follow_seen records that id and a
# re-delivery of the envelope is refused as a duplicate, as it would be had
# the relay copy itself been passed on. relay_replay / relay_ts stay unset (a
# live direct-Twitch event), so RSCustom alerts on it. Twitcher's copy was
# only ever stored by the router (nothing else listens to
# RSTwitcher.followed), so setting the id on it is safe.
static func _twitch_copy_for(twitch_data: RSTwitchEventData, relay_data: RSTwitchEventData) -> RSTwitchEventData:
	twitch_data.relay_event_id = relay_data.relay_event_id
	twitch_data.relay_seq = relay_data.relay_seq
	return twitch_data


# Records who owns follows now and hands them over when the owner changed
# since the last call. Cheap; called on the relay's status and
# subscription-set signals and before every routed follow.
func _sync_follow_owner() -> void:
	var now := "relay" if follow_source() == nivek_relay else "twitch"
	var was := _follow_owner_seen
	_follow_owner_seen = now
	if not was.is_empty() and was != now:
		_hand_over_follows(now)


# Follows just moved to `src`: passes on, once, each copy from `src` that was
# dropped (the other source owned follows) and is still in the window
# unpaired, i.e. the other source never delivered it. E.g. Twitcher's follow
# dropped while the relay owned follows, then a revocation or the relay
# closing before it sent its copy. Each stays remembered as delivered, so the
# other source's late copy pairs with it and is dropped. The relay's replayed
# backlog is never passed on.
func _hand_over_follows(src: String) -> void:
	_prune_follows()
	var due: Array[Dictionary] = []
	for e: Dictionary in _follow_recent:
		if e["src"] == src and not e["delivered"] and not e["backlog"]:
			e["delivered"] = true
			due.append(e)
	for e: Dictionary in due:
		follow_handed_over[src] += 1
		follow_routed[src] += 1
		_log.d("follow from %s passed on: dropped while the other source owned follows, which it no longer does" % src)
		followed.emit(e["data"])


## The key under which the Twitcher and relay copies of one follow match (both
## are built by RSTwitchEventData.create_from_event_body from the same Twitch
## fields, RSNivekRelay.follow_event_body on the relay side):
## follow:<user>:<followed_at>. followed_at is Twitch's own timestamp of the
## follow, passed through verbatim by Twitcher and by nivek, so both copies of
## one follow carry the same value while two follows by the same user
## (unfollow, follow again) get different keys; a follow without it falls back
## to follow:<user>. The user is the numeric id when set, else the login, else
## the display name, lowercased and stripped. "" (never deduped) when no user
## is named. Static for the smoke test.
static func follow_dedupe_key(data: RSTwitchEventData) -> String:
	if data == null:
		return ""
	var who := ""
	if data.user_id > 0:
		who = str(data.user_id)
	elif not data.username.strip_edges().is_empty():
		who = "login:" + data.username.strip_edges().to_lower()
	elif not data.display_name.strip_edges().is_empty():
		who = "name:" + data.display_name.strip_edges().to_lower()
	else:
		return ""
	var followed_at := data.followed_at.strip_edges()
	if followed_at.is_empty():
		return "follow:%s" % who
	return "follow:%s:%s" % [who, followed_at]


## Forgets every remembered follow (cross-source dedupe). The smoke test calls
## it between checks, standing in for the window passing.
func clear_follow_dedupe() -> void:
	_follow_recent.clear()


# Drops expired entries, then removes and returns the oldest unpaired entry
# for `key` from the source other than `src` ({} when none, or key is "").
func _take_follow_pair(key: String, src: String) -> Dictionary:
	_prune_follows()
	if key.is_empty():
		return {}
	for i in _follow_recent.size():
		var e: Dictionary = _follow_recent[i]
		if e["key"] == key and e["src"] != src:
			_follow_recent.remove_at(i)
			return e
	return {}


# Drops remembered follows older than the window.
func _prune_follows() -> void:
	var now := Time.get_ticks_msec()
	while not _follow_recent.is_empty() and now - int(_follow_recent[0]["t"]) > FOLLOW_DEDUPE_WINDOW_MS:
		_follow_recent.remove_at(0)


# `refused`: a relay owner's replayed or stale copy that was passed on (and
# refused by RSCustom) while undelivered as far as pairing goes
# (_route_follow); never handed over.
func _remember_follow(key: String, src: String, data: RSTwitchEventData, delivered: bool, refused: bool = false) -> void:
	if key.is_empty():
		return
	_follow_recent.append({"key": key, "src": src, "t": Time.get_ticks_msec(), "delivered": delivered,
		"data": data, "backlog": refused or (src == "relay" and data != null and data.relay_replay),
		"refused": refused})
	while _follow_recent.size() > FOLLOW_DEDUPE_MAX:
		_follow_recent.remove_at(0)


# ===================== SUBS, GIFT BATCHES, RESUBS, RAIDS =====================
# Same idea as the follow router, one owner per kind. Twitch gives the two
# sources' copies of one event different message ids (separate EventSub
# subscriptions), so they are matched on content (sub_raid_dedupe_key), and
# only ACROSS sources: copies from one source are never matched with each
# other, so two real events with the same content (two gifted subs to one
# viewer, one raider twice) each show. Within the relay, a re-sent envelope is
# caught by its id (_sub_raid_relay_ids). Unlike follows, a relay copy that is
# replayed or stale (RSCustom.sub_raid_stale_reason) is never passed on (no
# wall of old alerts at Start; Twitcher never showed what happened while the
# overlay was closed either); Twitcher's live copy of the same event still is.

## Relay kind -> the RSMain signal its events are passed on with; the same
## signal names exist on RSTwitcher and RSNivekRelay
## (RSNivekRelay.SUB_RAID_SIGNALS). RSCustom alerts on subscribed and raided
## and RSSummaryMng counts them; sub_gifted and resubscribed have no alert, as
## on the Twitcher path before (a gifted sub's alert comes from each
## recipient's subscribe event).
signal subscribed(data: RSTwitchEventData)
signal sub_gifted(data: RSTwitchEventData)
signal resubscribed(data: RSTwitchEventData)
signal raided(data: RSTwitchEventData)

## Per source ("twitch" / "relay") of the copy, all four kinds together (read
## by the smoke test): passed on; dropped because the other source owned the
## kind; dropped because the other source already passed the same event on;
## passed on as non-owner because the other source's copy had been dropped
## undelivered; passed on at an ownership change (_hand_over_sub_raid).
var sub_raid_routed := {"twitch": 0, "relay": 0}
var sub_raid_dropped := {"twitch": 0, "relay": 0}
var sub_raid_cross_dupes := {"twitch": 0, "relay": 0}
var sub_raid_rescued := {"twitch": 0, "relay": 0}
var sub_raid_handed_over := {"twitch": 0, "relay": 0}
## Relay copies dropped because their envelope id was seen before.
var sub_raid_id_dupes: int = 0
## Relay copies not passed on because they were replayed or stale
## (RSCustom.sub_raid_stale_reason).
var sub_raid_refused: int = 0
## Pairing window and cap, as for follows.
const SUB_RAID_DEDUPE_WINDOW_MS := 60_000
const SUB_RAID_DEDUPE_MAX := 512
# Recent copies not yet paired with the other source's copy, oldest first:
# {kind, key, src, t (ticks ms), delivered: bool, data, backlog: bool (a relay
# copy that was replayed or stale: never handed over)}.
var _sub_raid_recent: Array[Dictionary] = []
# kind -> owner ("twitch" / "relay") as last seen (_sync_sub_raid_owners).
var _sub_raid_owner_seen: Dictionary = {}
# Relay envelope ids already seen by the router (any kind), in memory: a re-sent envelope
# (same id, new seq) is dropped. A crash re-delivers in the pre-ready backlog,
# which is never passed on anyway.
var _sub_raid_relay_ids := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)


## The source whose copy of relay kind `kind` (subscribe, sub_gift, resub,
## raid) is passed on right now: the relay while it is configured, caught up
## and nivek's latest enabled_subscription_types lists the kind's EventSub type
## (RSNivekRelay.handles_subscription), else Twitcher. With only a device token
## (no Twitcher at all) nivek confirms the types it subscribed, so the relay
## delivers all of them.
func sub_raid_source(kind: String) -> Object:
	var type: String = RSNivekRelay.SUB_RAID_SUBSCRIPTIONS.get(kind, "")
	if nivek_relay != null and not type.is_empty() and nivek_relay.handles_subscription(type):
		return nivek_relay
	return twitcher


# Connects both sources' sub / gift / resub / raid signals to the router, once
# (idempotent). Called from _start_sources, never at launch.
func _wire_sub_raid_router() -> void:
	for sig: StringName in RSNivekRelay.SUB_RAID_SIGNALS.values():
		if twitcher != null and not twitcher.is_connected(sig, _on_twitch_sub_raid):
			twitcher.connect(sig, _on_twitch_sub_raid)
		if nivek_relay != null and not nivek_relay.is_connected(sig, _on_relay_sub_raid):
			nivek_relay.connect(sig, _on_relay_sub_raid)
	if nivek_relay != null:
		if not nivek_relay.status_changed.is_connected(_sync_sub_raid_owners):
			nivek_relay.status_changed.connect(_sync_sub_raid_owners)
		if not nivek_relay.enabled_subscription_types_changed.is_connected(_on_relay_types_changed_sub_raid):
			nivek_relay.enabled_subscription_types_changed.connect(_on_relay_types_changed_sub_raid)
	_sync_sub_raid_owners()


func _on_relay_types_changed_sub_raid(_types: PackedStringArray) -> void:
	_sync_sub_raid_owners()


func _on_twitch_sub_raid(data: RSTwitchEventData) -> void:
	_route_sub_raid(data, "twitch")


func _on_relay_sub_raid(data: RSTwitchEventData) -> void:
	_route_sub_raid(data, "relay")


## The relay kind of an RSTwitchEventData type (channel.subscribe ->
## subscribe, ...), "" for any other type.
static func sub_raid_kind(type: String) -> String:
	for kind: String in RSNivekRelay.SUB_RAID_SUBSCRIPTIONS:
		if RSNivekRelay.SUB_RAID_SUBSCRIPTIONS[kind] == type:
			return kind
	return ""


# Passes `data` (from `src`) on at most once per event:
# 1. A relay copy whose envelope id was routed before: dropped.
# 2. It pairs with the oldest unpaired copy of the same event
#    (sub_raid_dedupe_key) from the OTHER source in the window, using it up:
#    - that copy was passed on: dropped (sub_raid_cross_dupes);
#    - it was dropped undelivered: this one is passed on, owner or not (a
#      relay copy that is replayed or stale gives way to Twitcher's copy), so
#      an event both sources saw is never lost (sub_raid_rescued when not
#      the owner).
# 3. No pair: the owner's live copy is passed on; otherwise dropped
#    (sub_raid_dropped / sub_raid_refused) and remembered, so the other
#    source's copy, or an ownership change (_hand_over_sub_raid), can still
#    pass the event on once.
func _route_sub_raid(data: RSTwitchEventData, src: String) -> void:
	if data == null:
		return
	var kind := sub_raid_kind(data.type)
	if kind.is_empty():
		return
	_sync_sub_raid_owners()
	var other := "twitch" if src == "relay" else "relay"
	var owner: bool = (sub_raid_source(kind) == nivek_relay) == (src == "relay")
	if src == "relay" and not data.relay_event_id.is_empty() \
			and _sub_raid_relay_ids.has("%s:%s" % [kind, data.relay_event_id]):
		sub_raid_id_dupes += 1
		_log.d("%s from relay dropped: envelope already routed" % kind)
		return
	# Recorded whatever happens to this copy below: a re-send of the envelope
	# is never routed again.
	_remember_relay_id(kind, data, src)
	var live: bool = src == "twitch" or RSCustom.sub_raid_stale_reason(data).is_empty()
	var key := sub_raid_dedupe_key(data)
	var paired := _take_sub_raid_pair(key, other)
	if paired.get("delivered", false):
		sub_raid_cross_dupes[src] += 1
		_log.d("%s from %s dropped: the other source already passed it on" % [kind, src])
		return
	if not paired.is_empty():
		# The other source's copy was dropped undelivered: one of the two goes.
		if not live:
			data = paired["data"] # Twitcher's live copy
			src = other
		if not owner:
			sub_raid_rescued[src] += 1
		_deliver_sub_raid(kind, data, src)
		return
	if owner and live:
		_remember_sub_raid(kind, key, src, data, true)
		_deliver_sub_raid(kind, data, src)
		return
	_remember_sub_raid(kind, key, src, data, false)
	if not live:
		sub_raid_refused += 1
		_log.d("%s from relay not passed on: %s" % [kind, RSCustom.sub_raid_stale_reason(data)])
	else:
		sub_raid_dropped[src] += 1
		_log.d("%s from %s dropped: the other source owns it" % [kind, src])


func _deliver_sub_raid(kind: String, data: RSTwitchEventData, src: String) -> void:
	sub_raid_routed[src] += 1
	emit_signal(RSNivekRelay.SUB_RAID_SIGNALS[kind], data)


func _remember_relay_id(kind: String, data: RSTwitchEventData, src: String) -> void:
	if src == "relay" and not data.relay_event_id.is_empty():
		_sub_raid_relay_ids.check_and_record("%s:%s" % [kind, data.relay_event_id])


# Records each kind's owner and hands a kind over when its owner changed.
func _sync_sub_raid_owners() -> void:
	for kind: String in RSNivekRelay.SUB_RAID_SUBSCRIPTIONS:
		var now := "relay" if sub_raid_source(kind) == nivek_relay else "twitch"
		var was: String = _sub_raid_owner_seen.get(kind, "")
		_sub_raid_owner_seen[kind] = now
		if not was.is_empty() and was != now:
			_hand_over_sub_raid(kind, now)


# `kind` just moved to `src`: passes on, once, each copy of that kind from
# `src` that was dropped while the other source owned it and is still
# unpaired in the window (the other source never delivered it). It stays
# remembered as delivered, so the other source's late copy is dropped.
func _hand_over_sub_raid(kind: String, src: String) -> void:
	_prune_sub_raid()
	var due: Array[Dictionary] = []
	for e: Dictionary in _sub_raid_recent:
		if e["kind"] == kind and e["src"] == src and not e["delivered"] and not e["backlog"]:
			e["delivered"] = true
			due.append(e)
	for e: Dictionary in due:
		sub_raid_handed_over[src] += 1
		_log.d("%s from %s passed on: dropped while the other source owned it" % [kind, src])
		_deliver_sub_raid(kind, e["data"], src)


## The key under which the Twitcher and relay copies of one sub, gift batch,
## resub or raid match: the kind, the viewer (numeric id, else login, else
## display name; the raider for a raid, "anonymous" for an anonymous gift) and
## the content fields both sources carry: tier and is_gift (subscribe), tier
## and total (sub_gift), tier and cumulative_months (resub), viewers (raid).
## Never used to match two copies from the same source. "" (never paired) for
## another type or when no viewer is named. Static for the smoke test.
static func sub_raid_dedupe_key(data: RSTwitchEventData) -> String:
	if data == null:
		return ""
	var kind := sub_raid_kind(data.type)
	if kind.is_empty():
		return ""
	var who := ""
	if kind == "raid":
		who = _who(data.from_broadcaster_user_id, data.from_broadcaster_username, data.from_broadcaster_display_name)
	elif kind == "sub_gift" and data.is_anonymous:
		who = "anonymous"
	else:
		who = _who(data.user_id, data.username, data.display_name)
	if who.is_empty():
		return ""
	if kind == "subscribe":
		return "subscribe:%s:%d:%s" % [who, data.tier, data.is_gift]
	if kind == "sub_gift":
		return "sub_gift:%s:%d:%d" % [who, data.tier, data.total]
	if kind == "resub":
		return "resub:%s:%d:%d" % [who, data.tier, data.cumulative_months]
	return "raid:%s:%d" % [who, data.viewers]


static func _who(user_id: int, login: String, display: String) -> String:
	if user_id > 0:
		return str(user_id)
	if not login.strip_edges().is_empty():
		return "login:" + login.strip_edges().to_lower()
	if not display.strip_edges().is_empty():
		return "name:" + display.strip_edges().to_lower()
	return ""


## Forgets every remembered copy and relay id (the smoke test calls it between
## checks, standing in for the window passing).
func clear_sub_raid_dedupe() -> void:
	_sub_raid_recent.clear()
	_sub_raid_relay_ids = RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)


func _take_sub_raid_pair(key: String, from_src: String) -> Dictionary:
	_prune_sub_raid()
	if key.is_empty():
		return {}
	for i in _sub_raid_recent.size():
		var e: Dictionary = _sub_raid_recent[i]
		if e["key"] == key and e["src"] == from_src:
			_sub_raid_recent.remove_at(i)
			return e
	return {}


func _prune_sub_raid() -> void:
	var now := Time.get_ticks_msec()
	while not _sub_raid_recent.is_empty() and now - int(_sub_raid_recent[0]["t"]) > SUB_RAID_DEDUPE_WINDOW_MS:
		_sub_raid_recent.remove_at(0)


func _remember_sub_raid(kind: String, key: String, src: String, data: RSTwitchEventData, delivered: bool) -> void:
	if key.is_empty():
		return
	var backlog: bool = src == "relay" and not RSCustom.sub_raid_stale_reason(data).is_empty()
	_sub_raid_recent.append({"kind": kind, "key": key, "src": src, "t": Time.get_ticks_msec(),
		"delivered": delivered, "data": data, "backlog": backlog})
	while _sub_raid_recent.size() > SUB_RAID_DEDUPE_MAX:
		_sub_raid_recent.remove_at(0)


# ============================ STREAMER IDENTITY ==============================
## Times a ready frame filled a blank broadcaster_id / broadcaster_name (read
## by the smoke test).
var relay_identity_filled: int = 0


## nivek's ready frame named the streamer (RSNivekRelay.broadcaster_identity_received).
## Fills only blank settings, like RSTwitcher.ensure_broadcaster_id after a
## sign-in: never replaces a saved value (fill_blank_broadcaster). Saves,
## points a running Twitcher's chat / EventSub conditions at a newly filled
## id, and refreshes the config window's channel row. Returns whether anything was
## filled. Logs the login only, never an id.
func apply_relay_identity(user_id: String, user_login: String) -> bool:
	var filled := fill_blank_broadcaster(settings, user_id, user_login)
	if filled.is_empty():
		return false
	relay_identity_filled += 1
	save_settings()
	_log.i("Broadcaster %s filled from the nivek relay: %s" % [" and ".join(filled), settings.broadcaster_name])
	# Twitcher running (EventSub / chat started) with no broadcaster yet: point
	# it at the filled id, as ensure_broadcaster_id would. Not running (device
	# token only): nothing to point; connect_to_twitch applies it if it starts.
	if filled.has("broadcaster_id") and is_instance_valid(twitcher) and twitcher.is_ready:
		twitcher.apply_chat_identity()
		twitcher.apply_broadcaster_id(settings.broadcaster_id)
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


## Re-points the cheer consumers at whatever cheer_source() now returns.
## RSCustom and RSSummaryMng bind once in their own start(), so a device token
## entered after boot would otherwise leave cheers on the path that was live at
## startup. Idempotent: safe to call whenever the relay is reconfigured. A no-op
## before the overlay is started: the consumers bind in their start() then.
func rebind_cheer_source() -> void:
	if not overlay_active:
		return
	var consumers: Array[Callable] = [custom.on_cheered, summary_mng._on_cheered]
	_rebind_source(&"cheered", cheer_source(), consumers)


## Re-points the channel-point redemption consumers at whatever
## redemption_source() now returns, like rebind_cheer_source (same rules: called
## when the device token changes, idempotent, a no-op before Start).
func rebind_redemption_source() -> void:
	if not overlay_active:
		return
	var consumers: Array[Callable] = [custom.on_channel_points_redeemed, summary_mng._on_channel_points_redeemed]
	_rebind_source(&"channel_points_redeemed", redemption_source(), consumers)


# Connects each consumer to `signal_name` on `active` and disconnects it from
# the other source (twitcher / nivek_relay), so exactly one source delivers.
func _rebind_source(signal_name: StringName, active: Object, consumers: Array[Callable]) -> void:
	for source: Object in [twitcher, nivek_relay]:
		if source == null:
			continue
		for consumer: Callable in consumers:
			var should_bind: bool = source == active
			var is_bound: bool = source.is_connected(signal_name, consumer)
			if should_bind and not is_bound:
				source.connect(signal_name, consumer)
			elif not should_bind and is_bound:
				source.disconnect(signal_name, consumer)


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


## Returns OK when settings.tres was written. Files that must match what is
## saved on disk are only touched after that (the Twitch sign-in reset marker,
## RSTwitcher.sync_sign_in_reset_marker).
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
	# Only now that the new client ID is on disk: a restart after a failed save
	# still has the old ID on disk and must keep the old sign-in.
	if is_instance_valid(twitcher) and not twitcher.sync_sign_in_reset_marker():
		# settings.tres is saved; only the sign-in reset marker is behind (#76
		# low). Its pending state is kept, so the next save retries it; stay
		# dirty so a close request or quit retries too. The debounce timer is
		# not restarted here, so a marker that keeps failing never loops.
		_settings_dirty = true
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
			_info: TwitchCommandInfo = null,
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
