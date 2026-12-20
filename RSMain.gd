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
	# sources in _start_sources(); cheer and thanks only load assets / log here.
	event_alerts = RSEventAlerts.new()
	event_alerts.name = &"RSEventAlerts"
	$Modules.add_child(event_alerts)
	cheer = RSCheer.new()
	cheer.name = &"RSCheer"
	$Modules.add_child(cheer)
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
# Twitch, then the relay before the cheer, redemption and follow / sub / raid
# consumers (custom, summary_mng) bind, so cheer_source() / redemption_source()
# resolve to it when it is configured. Follows, subs and raids go through the
# audience router (wired here, before the consumers bind to its signals).
func _start_sources() -> void:
	twitcher.start()
	nivek_relay.start()
	_wire_audience_router()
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


## Follows, subs and incoming raids, routed per kind ("follow", "subscribe",
## "raid"): the nivek relay when it owns the kind right now, otherwise
## Twitcher. The relay owns a kind only while it is configured, connected and
## caught up ("ready"), and nivek's latest enabled_subscription_types (ready frame,
## or a live `subscriptions` frame that added or revoked types) confirms every
## EventSub type the kind needs
## (RSNivekRelay.handles_audience_kind; subscribe needs channel.subscribe,
## channel.subscription.gift and channel.subscription.message). An older
## nivek without the field, a scope nivek lacks (403 on subscription
## creation), the relay down, or before ready: Twitcher. Unknown kind: twitcher.
func audience_source(kind: String) -> Object:
	if nivek_relay != null and nivek_relay.handles_audience_kind(kind):
		return nivek_relay
	return twitcher


## Follows, subs and raids from whichever source owns the kind at the moment
## the event arrives (audience_source(kind)), each event once. RSCustom (alerts)
## and RSSummaryMng (counts) bind here, never to RSTwitcher or RSNivekRelay
## directly. Both sources stay wired (_wire_audience_router), and the copy from
## the other source is dropped (audience_dropped), so a relay coming up or going
## down mid-stream needs no rebind. Around an ownership switch both sources can
## deliver the same event as owner (Twitcher before ready, the relay's flush
## right after; or the reverse on a revocation); the cross-source dedupe in
## _route_audience drops the second copy (audience_cross_dupes), so nothing is
## shown or counted twice. A copy dropped because the other source owned the
## kind is passed on when the kind moves to its source within the dedupe window
## and the other source never delivered it (_hand_over_audience), so a switch
## loses nothing either.
signal audience_followed(data: RSTwitchEventData)
signal audience_subscribed(data: RSTwitchEventData)
signal audience_raided(data: RSTwitchEventData)

## Audience events passed on, per source (read by the smoke test).
var audience_routed := {"twitch": 0, "relay": 0}
## Audience events dropped because the other source owned their kind.
var audience_dropped := {"twitch": 0, "relay": 0}
## Audience events dropped because the other source already delivered the
## same event (cross-source dedupe, _route_audience), per source of the copy
## that was dropped (read by the smoke test).
var audience_cross_dupes := {"twitch": 0, "relay": 0}
## Audience events passed on from the non-owner because the other source's copy
## had been dropped as non-owner and ownership moved without a handover
## (_route_audience; a safety net, _hand_over_audience normally runs first).
## Keyed by the source of the copy that arrived; the copy passed on is always
## Twitcher's when there is one.
var audience_cross_rescued := {"twitch": 0, "relay": 0}
## Copies dropped while the other source owned their kind, passed on when the
## kind moved to their source within the dedupe window (_hand_over_audience),
## per source of the copy passed on (read by the smoke test).
var audience_handed_over := {"twitch": 0, "relay": 0}
## Twitcher copies passed on, while the relay owned their kind, because they
## paired with the relay's replayed copy of the same event (a history entry,
## _route_audience): the relay sent that event only in its pre-ready backlog
## and will not send it again (read by the smoke test).
var audience_history_delivered := 0

## How long one source's copy of a follow / sub / raid can pair with the other
## source's copy (cross-source dedupe). nivek flushes what arrived during the
## replay right after "ready", and Twitcher's copy of the same event is seconds
## apart, so 60 s is ample without holding anything long.
const AUDIENCE_DEDUPE_WINDOW_MS := 60_000
## Cap on remembered events (a follow-bot wave): oldest dropped first.
const AUDIENCE_DEDUPE_MAX := 512
## How old (event age, from its relay_ts) a dropped replayed relay copy may be
## and still be kept as a history entry (_remember_audience_history). Short, so
## an old backlog event can't pair with a later, different event that has the
## same key: Twitcher's copy of an event the relay missed while disconnected
## arrives within seconds of it happening.
const AUDIENCE_HISTORY_MAX_AGE_S := 10.0
# Recent audience events not yet paired with the other source's copy, oldest
# first: {kind: String, key: String, src: "twitch" / "relay", t: int (ticks
# ms, arrival), delivered: bool (passed on, or false: dropped because the other
# source owned the kind), data: RSTwitchEventData (the copy itself, passed on
# by a handover or a rescue)}. Undelivered entries are only ever from the
# current non-owner of their kind: a handover delivers them when that changes.
# History entries (history: true, src "relay", delivered false, data null,
# relay_ts: float, base_age_s: float, hid: int, unique) are the relay's dropped
# replayed copies: only a non-owner Twitcher copy pairs with one, a handover
# never passes one on, and each expires AUDIENCE_HISTORY_MAX_AGE_S after the
# event happened (_audience_history_age_s), except while linked: listed in
# the candidates (Array of hid) of a Twitcher copy shown as owner before ready
# that is still remembered (_link_audience_history, _audience_linked_hids). A
# link is never stored on the history entry itself, so a Twitcher copy that is
# removed (paired with another relay copy, or out of the window) unlinks its
# candidates at once. A Twitcher copy passed on through a history entry
# is remembered as delivered with via_history: Dictionary (the history entry it
# used up, put back, dated to the relay's copy, if a relay copy of the same key
# pairs with it, see _route_audience; a Twitcher copy shown as owner gets one
# when the kind moves to the relay, _pair_audience_history_on_handover) and
# via_t: int (ticks ms when it got via_history: its arrival, or the handover),
# and expires AUDIENCE_HISTORY_MAX_AGE_S after via_t.
var _audience_recent: Array[Dictionary] = []
# The owner ("twitch" / "relay") of each audience kind as the router last saw
# it (_sync_audience_owners); a change hands the kind over.
var _audience_owner_seen := {}
# Next history entry id (hid; see _audience_recent).
var _audience_hid_next := 0


# Connects both sources' followed / subscribed / raided to the router, once
# (idempotent). Called from _start_sources, never at launch.
func _wire_audience_router() -> void:
	var pairs: Array = [
		[twitcher, &"followed", _on_twitch_followed], [twitcher, &"subscribed", _on_twitch_subscribed],
		[twitcher, &"raided", _on_twitch_raided],
		[nivek_relay, &"followed", _on_relay_followed], [nivek_relay, &"subscribed", _on_relay_subscribed],
		[nivek_relay, &"raided", _on_relay_raided],
	]
	for pair: Array in pairs:
		var source: Object = pair[0]
		if source != null and not source.is_connected(pair[1], pair[2]):
			source.connect(pair[1], pair[2])
	# Ownership moves when the relay connects, closes, gets ready or a
	# `subscriptions` frame changes the set: hand the kind over right then
	# (_route_audience also checks before every event, for a change that came
	# without a signal, e.g. the device token cleared in settings).
	if nivek_relay != null:
		if not nivek_relay.status_changed.is_connected(_sync_audience_owners):
			nivek_relay.status_changed.connect(_sync_audience_owners)
		if not nivek_relay.enabled_subscription_types_changed.is_connected(_on_relay_subscription_types_changed):
			nivek_relay.enabled_subscription_types_changed.connect(_on_relay_subscription_types_changed)
	_sync_audience_owners()


func _on_relay_subscription_types_changed(_types: PackedStringArray) -> void:
	_sync_audience_owners()


func _on_twitch_followed(data: RSTwitchEventData) -> void:
	_route_audience("follow", data, twitcher)
func _on_twitch_subscribed(data: RSTwitchEventData) -> void:
	_route_audience("subscribe", data, twitcher)
func _on_twitch_raided(data: RSTwitchEventData) -> void:
	_route_audience("raid", data, twitcher)
func _on_relay_followed(data: RSTwitchEventData) -> void:
	_route_audience("follow", data, nivek_relay)
func _on_relay_subscribed(data: RSTwitchEventData) -> void:
	_route_audience("subscribe", data, nivek_relay)
func _on_relay_raided(data: RSTwitchEventData) -> void:
	_route_audience("raid", data, nivek_relay)


# Passes `data` on only when `source` owns `kind` right now and the other
# source has not already delivered the same event. The relay's replayed
# backlog arrives before "ready", so it is always dropped: Twitcher owned the
# kind then (and delivered live what happened while the relay was down); the
# relay's cursor still moves past it. Debug log only (a follow-bot wave would
# flood info), no names.
#
# Cross-source dedupe (Twitcher copies carry no relay_event_id, so the id
# dedupe in RSCustom / RSSummaryMng can't see them): every copy pairs with at
# most one unpaired copy of the same event (audience_dedupe_key) from the
# OTHER source seen in the last AUDIENCE_DEDUPE_WINDOW_MS, and that entry is
# used up. If the paired copy was delivered, this one is dropped
# (audience_cross_dupes). Otherwise the usual ownership rule decides. A copy
# that pairs with nothing is remembered, with its data: a dropped one is
# passed on later if its kind moves to its source inside the window
# (_hand_over_audience, e.g. Twitcher's copy dropped while the relay owned the
# kind, then a revocation or the relay closing before it sent its copy).
# Copies from the same source never pair, so two real events with the same key
# (two gifted subs to the same viewer, the same raider twice) both go through,
# and each copy from one source can cancel only one copy from the other.
#
# A replayed relay copy (pre-ready backlog, or flagged replay/backfill by
# nivek) is history: dropped (not the owner, or refused by RSCustom anyway), it
# may still cancel one copy Twitcher delivered. One that pairs with nothing is
# kept as a history entry only while the event is at most
# AUDIENCE_HISTORY_MAX_AGE_S old (by its relay_ts; older or untimestamped:
# not kept). Only a Twitcher copy that arrives while the relay owns the kind
# pairs with it, and that Twitcher copy is passed on
# (audience_history_delivered): the relay sent the event only in its backlog,
# while Twitcher owned the kind, and won't send it again, so without this the
# event would be lost once ready moved the kind to the relay. A history entry
# never pairs with another relay copy, a Twitcher copy delivered as owner
# never takes one, and a handover never passes one on. The age limit keeps an
# old backlog event from pairing with a later, different event that has the
# same key. A Twitcher copy matching both a remembered relay copy and a history
# entry pairs with the remembered relay copy (_take_audience_pair): that is the
# relay's live copy of the same live event, while the history entry is an
# older event that only shares the key.
#
# A Twitcher copy passed on through a history entry is remembered as delivered
# (via_history), so the relay's copy of the same event pairs with it and is
# dropped. The key can't tell whether that Twitcher copy was the backlog
# event A or a later same-key event B (two gifted subs to the same viewer), so
# the relay's copy of B is handled by counting copies, not by guessing:
# - Another Twitcher copy with the key is waiting (dropped as non-owner, not
#   yet paired): Twitcher has then sent a copy of both A and B, one of them
#   shown through the history entry, so the relay's live copy pairs with the
#   waiting one and is shown (_take_audience_pair prefers it over the
#   via_history entry). Nothing is owed any more.
# - None waiting: the relay's copy is dropped against the via_history entry,
#   which stood for one of A and B, and exactly one Twitcher copy (the other
#   one) is still owed. The history entry is put back for it
#   (_restore_audience_history), dated to the relay's copy, since the owed
#   copy may be B's own, seconds behind the relay's, and A's original age
#   limit could run out first. That Twitcher copy is then shown through it.
#   This holds for any relay copy that pairs with a via_history entry: live
#   or replayed (B happened while the relay was down again and comes back in
#   the next backlog), and whether or not the relay owns the kind then (a
#   replayed copy before ready never does). Without it, Twitcher's copy of B
#   arriving after the next ready would pair with nothing and be lost.
# A history entry and a Twitcher copy shown as owner (before ready, Twitcher's
# copy arriving after the relay's replayed one) can't pair when they meet: the
# entry's age is judged on nivek's clock only once ready arrives. The Twitcher
# copy records every history entry of its key then present as a candidate
# (_link_audience_history), which keeps those entries past their age limit
# while that copy is remembered and the kind has not moved to the relay. At
# that handover (_pair_audience_history_on_handover) each such copy, oldest
# first, pairs with its oldest candidate still there whose event was at most
# AUDIENCE_HISTORY_MAX_AGE_S old when the Twitcher copy arrived, however late
# ready came: the Twitcher copy is remembered as shown through that entry
# (via_history, via_t = the handover) and the entry is used up, exactly as if
# it had arrived after ready. Left apart, the Twitcher copy (60 s) outlives
# the entry (10 s) and the relay's live copy of a later same-key event would
# be dropped against it while Twitcher's copy of that event, finding no entry,
# is lost. Every candidate, not just the oldest: with two same-key backlog
# entries the older one may already have been too old when the Twitcher copy
# came, and the younger must then still be there to pair. Candidates are
# recorded whether or not another Twitcher copy lists them too (the handover
# uses each entry once), so a copy removed before ready (paired with another
# replayed relay copy) leaves its entries to the Twitcher copies after it.
# No candidate young enough: they were different events and the entries are
# dropped as usual.
# A via_history entry expires AUDIENCE_HISTORY_MAX_AGE_S after it got
# via_history (via_t: its arrival, or the handover that paired it): the
# relay's live copy is seconds behind Twitcher's, or, for a copy Twitcher sent
# before ready, seconds behind ready (nivek flushes right after ready what
# arrived during the replay), and a later real event must not pair with it.
# Counted from the arrival instead, a Twitcher copy that came 7 to 9 s before
# ready would expire a second or two after ready, before the relay's live copy
# of the same event, which would then pair with nothing and be shown again.
#
# Safety net: a copy from the non-owner that pairs with an undelivered copy
# means ownership moved without a handover (should not happen: the owners are
# synced first). The event is passed on once, never lost, and always as
# Twitcher's copy: a relay copy may be replayed or stale, which RSCustom
# refuses to alert on (audience_cross_rescued).
func _route_audience(kind: String, data: RSTwitchEventData, source: Object) -> void:
	_sync_audience_owners()
	var src := "relay" if source == nivek_relay else "twitch"
	var owner: bool = audience_source(kind) == source
	var key := audience_dedupe_key(kind, data)
	var historical: bool = src == "relay" and data != null and data.relay_replay
	var paired := _take_audience_pair(key, src, src == "twitch" and not owner)
	if src == "relay" and paired.has("via_history"):
		# A relay copy of this key (live or replayed, owner or not) used up a
		# Twitcher copy shown through a history entry. No other Twitcher copy
		# with this key was waiting (it would have paired first), so that
		# Twitcher copy stood for either this relay copy's event or the backlog
		# event, and Twitcher's copy of the other is still owed: put the entry
		# back for it, whatever happens to this relay copy below.
		_restore_audience_history(paired["via_history"], data)
	if paired.get("history", false):
		# Twitcher's copy, the relay owns the kind and sent this event only in
		# its replayed backlog (dropped then): pass Twitcher's copy on, once,
		# and remember it as delivered so the relay's live copy pairs with it
		# should this copy have been a later same-key event instead.
		audience_history_delivered += 1
		audience_routed[src] += 1
		_remember_audience(kind, key, src, data, true, paired)
		_log.d("%s from %s passed on: the relay sent it only in its replayed backlog" % [kind, src])
		_emit_audience(kind, data)
		return
	if not owner and not paired.is_empty() and not paired.get("delivered", false):
		audience_cross_rescued[src] += 1
		owner = true
		_log.d("%s from %s passed on: the other source's copy was dropped before ownership moved" % [kind, src])
		if src == "relay" and paired.get("data") != null:
			data = paired["data"] # Twitcher's copy: never replayed or stale
			src = "twitch"
	if not owner:
		if paired.is_empty():
			if historical:
				_remember_audience_history(kind, key, data)
			else:
				_remember_audience(kind, key, src, data, false)
		audience_dropped[src] += 1
		_log.d("%s from %s dropped: %s is handled by the other source" % [kind, src, kind])
		return
	if paired.get("delivered", false):
		audience_cross_dupes[src] += 1
		_log.d("%s from %s dropped: the other source already delivered it" % [kind, src])
		return
	if paired.is_empty():
		var shown := _remember_audience(kind, key, src, data, true)
		if src == "twitch":
			_link_audience_history(shown)
	audience_routed[src] += 1
	_emit_audience(kind, data)


func _emit_audience(kind: String, data: RSTwitchEventData) -> void:
	match kind:
		"follow":
			audience_followed.emit(data)
		"subscribe":
			audience_subscribed.emit(data)
		"raid":
			audience_raided.emit(data)


# Records who owns each audience kind now and hands over every kind whose
# owner changed since the last call. Cheap; called on the relay's status and
# subscription-set signals and before every routed event.
func _sync_audience_owners() -> void:
	for kind: String in RSNivekRelay.AUDIENCE_REQUIRED_SUBSCRIPTIONS:
		var now := "relay" if audience_source(kind) == nivek_relay else "twitch"
		var was: String = _audience_owner_seen.get(kind, now)
		_audience_owner_seen[kind] = now
		if was != now:
			_hand_over_audience(kind, now)


# `kind` just moved to `src`: passes on, once, each copy of it from `src` that
# was dropped (the other source owned the kind) and is still in the window
# unpaired, i.e. the other source never delivered it. E.g. Twitcher's follow
# dropped while the relay owned follows, then a revocation or the relay closing
# before it sent its copy. Each stays remembered as delivered, so the other
# source's late copy (a live one, or the relay's replayed backlog after a
# reconnect) pairs with it and is dropped as a duplicate. History entries (the
# relay's replayed copies) are never passed on; moving to the relay pairs them
# with Twitcher copies shown as owner (_pair_audience_history_on_handover).
func _hand_over_audience(kind: String, src: String) -> void:
	_prune_audience()
	var due: Array[Dictionary] = []
	for e: Dictionary in _audience_recent:
		if e["kind"] == kind and e["src"] == src and not e["delivered"] and not e.get("history", false):
			e["delivered"] = true
			due.append(e)
	for e: Dictionary in due:
		if e.get("data") == null:
			continue
		audience_handed_over[src] += 1
		audience_routed[src] += 1
		_log.d("%s from %s passed on: dropped while the other source owned %s, which it no longer does" % [kind, src, kind])
		_emit_audience(kind, e["data"])
	if src == "relay":
		_pair_audience_history_on_handover(kind)


# A Twitcher copy just shown as owner (`shown`, from _route_audience): records
# the hid of every history entry of the same key now remembered as its
# candidates (none: nothing recorded). The relay's replayed copies came first
# (they would have paired with `shown` otherwise), and the two can't pair yet:
# an entry's age is judged on nivek's clock only once ready arrives. While
# `shown` is remembered its candidates don't expire (_prune_audience,
# _audience_linked_hids) until the kind moves to the relay, which pairs `shown`
# with its oldest candidate whose event was at most AUDIENCE_HISTORY_MAX_AGE_S
# old when `shown` arrived (_pair_audience_history_on_handover). Judged by its
# age at the handover instead, an entry 8 s old when Twitcher's copy came would
# be gone if ready came 3 s later, and Twitcher's copy, left plain for 60 s,
# would swallow the relay's live copy of a later same-key event, whose Twitcher
# copy would then pair with nothing: that event lost. All of them, linked to
# another Twitcher copy or not: the oldest may have been too old already, and
# another Twitcher copy listing an entry may be removed before ready (paired
# with another replayed relay copy); the handover uses each entry only once.
func _link_audience_history(shown: Dictionary) -> void:
	if shown.is_empty() or shown.has("candidates"):
		return
	var candidates: Array[int] = []
	for h: Dictionary in _audience_recent:
		if h.get("history", false) and h["key"] == shown["key"]:
			candidates.append(int(h["hid"]))
	if not candidates.is_empty():
		shown["candidates"] = candidates


# hid -> true for every history entry listed as a candidate by a Twitcher copy
# still remembered (see _link_audience_history). Computed, never stored on the
# entry, so a removed Twitcher copy unlinks its candidates by itself.
func _audience_linked_hids() -> Dictionary:
	var linked := {}
	for e: Dictionary in _audience_recent:
		if e.has("candidates"):
			for hid: int in e["candidates"]:
				linked[hid] = true
	return linked


# `kind` just moved to the relay: pairs its history entries with Twitcher
# copies shown as owner before. Such a copy arrived after the relay's replayed
# copy (it would have paired with it otherwise) while Twitcher owned the kind,
# when it could not take the entry (its age not yet known). It is marked as
# shown through the entry (via_history), which is used up, as a Twitcher copy
# arriving after ready would have done (see _route_audience): if it was really
# a later same-key event, the relay's live copy of that pairs with it and puts
# the entry back. via_t is now, not its arrival: the relay's live copy of the
# event it may stand for comes right after ready (_prune_audience). Nothing is
# passed on or counted here.
# - First each Twitcher copy with candidates (_link_audience_history), oldest
#   first, pairs with its oldest candidate still remembered whose event was at
#   most AUDIENCE_HISTORY_MAX_AGE_S old when that copy arrived (judged now, on
#   nivek's clock: the relay is ready), however old it is now. Validity only
#   narrows for a later copy or an older entry, so taking the oldest valid one
#   for the oldest copy first pairs off as many as possible. Its candidates
#   are dropped either way, which unlinks the entries no copy took: they are
#   judged by their age now, like any other.
# - Then, as before, each entry still within its age limit pairs with the
#   oldest Twitcher copy of its key shown as owner and not yet paired (no
#   via_history).
func _pair_audience_history_on_handover(kind: String) -> void:
	var now := Time.get_ticks_msec()
	for shown: Dictionary in _audience_recent.duplicate():
		if shown["kind"] != kind or not shown.has("candidates"):
			continue
		var candidates: Array = shown["candidates"]
		shown.erase("candidates")
		if shown.has("via_history"):
			continue
		for i in _audience_recent.size():
			var h: Dictionary = _audience_recent[i]
			if not h.get("history", false) or h["kind"] != kind or not candidates.has(int(h["hid"])):
				continue
			if _audience_history_age_s(h, int(shown["t"])) > AUDIENCE_HISTORY_MAX_AGE_S:
				continue
			shown["via_history"] = h
			shown["via_t"] = now
			_audience_recent.remove_at(i)
			_log.d("%s: Twitcher's copy shown before ready paired with the relay's replayed copy" % kind)
			break
	_prune_audience() # entries just unlinked are judged by their age now
	var i := 0
	while i < _audience_recent.size():
		var h: Dictionary = _audience_recent[i]
		if h["kind"] != kind or not h.get("history", false):
			i += 1
			continue
		var shown := {}
		for e: Dictionary in _audience_recent:
			if e["key"] == h["key"] and e["src"] == "twitch" and e["delivered"] \
					and not e.get("history", false) and not e.has("via_history") and not e.has("candidates"):
				shown = e
				break
		if shown.is_empty():
			i += 1
			continue
		shown["via_history"] = h
		shown["via_t"] = now
		_audience_recent.remove_at(i)
		_log.d("%s: Twitcher's copy shown before ready paired with the relay's replayed copy" % kind)


## The key under which the Twitcher and relay copies of one follow / sub / raid
## match (both are built by RSTwitchEventData.create_from_event_body from the
## same Twitch fields, audience_event_body on the relay side):
## follow:<user>:<followed_at>, subscribe:<user>:<tier>:<is_gift> (user = the
## recipient for a gifted sub; channel.subscribe has no gifter),
## raid:<from broadcaster>. followed_at is Twitch's own timestamp of the follow,
## passed through verbatim as a string by Twitcher and by nivek (live and
## replayed), so both copies of one follow carry the same value while two
## follows by the same user (unfollow, follow again) get different keys; a
## follow without it falls back to follow:<user>. The user is the numeric id
## when set, else the login, else the display name, lowercased and stripped.
## "" (never deduped) for another kind or when no user is named. Static for
## the smoke test.
static func audience_dedupe_key(kind: String, data: RSTwitchEventData) -> String:
	if data == null:
		return ""
	var who := ""
	match kind:
		"follow", "subscribe":
			who = _audience_who(data.user_id, data.username, data.display_name)
		"raid":
			who = _audience_who(data.from_broadcaster_user_id, data.from_broadcaster_username,
				data.from_broadcaster_display_name)
		_:
			return ""
	if who.is_empty():
		return ""
	if kind == "subscribe":
		return "subscribe:%s:%d:%s" % [who, data.tier, "gift" if data.is_gift else "self"]
	if kind == "follow":
		var followed_at := data.followed_at.strip_edges()
		if not followed_at.is_empty():
			return "follow:%s:%s" % [who, followed_at]
	return "%s:%s" % [kind, who]


static func _audience_who(id: int, login: String, display: String) -> String:
	if id > 0:
		return str(id)
	var l := login.strip_edges().to_lower()
	if not l.is_empty():
		return "login:" + l
	var d := display.strip_edges().to_lower()
	return "" if d.is_empty() else "name:" + d


## Forgets every remembered audience event (cross-source dedupe). The smoke
## test calls it between checks, standing in for the window passing.
func clear_audience_dedupe() -> void:
	_audience_recent.clear()


# Drops expired entries, then removes and returns the oldest unpaired entry
# for `key` from the source other than `src` ({} when none, or when key is "").
# History entries are skipped unless `take_history` (a Twitcher copy arriving
# while the relay owns the kind). Preference, oldest first within each: a plain
# entry, then a Twitcher copy passed on through a history entry (via_history),
# then a history entry. A remembered relay copy is the relay's copy of a live
# event, a better match than a backlog event that only shares the key; and a
# plain Twitcher copy is a copy of a live event the relay is still to send,
# while a via_history one may stand for the backlog event, which the relay
# never sends live (see _route_audience).
func _take_audience_pair(key: String, src: String, take_history: bool = false) -> Dictionary:
	_prune_audience()
	if key.is_empty():
		return {}
	var via_i := -1
	var history_i := -1
	var linked := _audience_linked_hids() if take_history else {}
	for i in _audience_recent.size():
		var e: Dictionary = _audience_recent[i]
		if e["key"] != key or e["src"] == src:
			continue
		if e.get("history", false):
			if take_history and history_i < 0 and not linked.has(int(e["hid"])):
				history_i = i
			continue
		if e.has("via_history"):
			if via_i < 0:
				via_i = i
			continue
		_audience_recent.remove_at(i)
		return e
	var at := via_i if via_i >= 0 else history_i
	if at < 0:
		return {}
	var taken: Dictionary = _audience_recent[at]
	_audience_recent.remove_at(at)
	return taken


# Drops remembered entries older than the window, history entries whose
# event is older than AUDIENCE_HISTORY_MAX_AGE_S, and Twitcher copies passed on
# through a history entry (via_history) more than AUDIENCE_HISTORY_MAX_AGE_S
# after they got it (via_t: their arrival, or the handover that paired them).
# A history entry listed as a candidate by a Twitcher copy shown as owner and
# still remembered (_audience_linked_hids, see _link_audience_history) is kept
# whatever its age until the kind moves to the relay, which pairs it or drops
# the candidates (_pair_audience_history_on_handover), or that Twitcher copy is
# removed (paired, or out of the window), or the window drops the entry.
# A via_history entry still never outlives the window (counted from its
# arrival, t), even when a late handover set via_t.
func _prune_audience() -> void:
	var now := Time.get_ticks_msec()
	while not _audience_recent.is_empty() and now - int(_audience_recent[0]["t"]) > AUDIENCE_DEDUPE_WINDOW_MS:
		_audience_recent.remove_at(0)
	var linked := _audience_linked_hids()
	for i in range(_audience_recent.size() - 1, -1, -1):
		var e: Dictionary = _audience_recent[i]
		if e.get("history", false) and not linked.has(int(e["hid"])) \
				and _audience_history_age_s(e) > AUDIENCE_HISTORY_MAX_AGE_S:
			_audience_recent.remove_at(i)
		elif e.has("via_history") and float(now - int(e.get("via_t", e["t"]))) > AUDIENCE_HISTORY_MAX_AGE_S * 1000.0:
			_audience_recent.remove_at(i)


# Age in seconds of the event behind a history entry, on nivek's clock where
# possible, never the PC's alone (a PC clock running fast would drop a fresh
# entry, one running slow would keep an old one):
# - its age on nivek's clock when it was replayed (newest relay ts then minus
#   its relay_ts) plus the time held since: a lower bound that needs no clock
#   at all, but is about 0 for the newest backlog event;
# - once the relay is ready: nivek's "now" (the PC clock minus the offset
#   measured on the ready frame's ts, RSNivekRelay.server_clock_offset_s)
#   minus its relay_ts. Only with a ready frame without a ts (no offset) is the
#   PC clock used as is, as the best estimate there is.
# The larger one is used. Before ready only the first counts: the entry is
# kept provisionally (nothing pairs with a history entry before the relay is
# ready and owns the kind), and every pairing prunes first, so it is judged on
# nivek's clock before it can pair.
# `at_ms` (ticks ms, default now): the age the event had at that earlier
# moment instead, judged with what is known now (nivek's clock once ready),
# e.g. when a linked Twitcher copy arrived (_pair_audience_history_on_handover).
func _audience_history_age_s(e: Dictionary, at_ms: int = -1) -> float:
	var now_ms := Time.get_ticks_msec()
	if at_ms < 0:
		at_ms = now_ms
	var held_s := maxf(0.0, float(at_ms - int(e["t"])) / 1000.0)
	var replay_age_s := float(e["base_age_s"]) + held_s
	if nivek_relay == null or not nivek_relay.is_ready():
		return replay_age_s
	var server_at := Time.get_unix_time_from_system() - float(now_ms - at_ms) / 1000.0 \
		- nivek_relay.server_clock_offset_s()
	return maxf(server_at - float(e["relay_ts"]), replay_age_s)


# Keeps a dropped replayed relay copy that paired with nothing as a history
# entry (see _route_audience), unless it has no relay_ts (age unknown) or the
# event is already older than AUDIENCE_HISTORY_MAX_AGE_S (_audience_history_age_s:
# before ready only its age within the backlog counts; it is judged on nivek's
# clock once ready arrives).
func _remember_audience_history(kind: String, key: String, data: RSTwitchEventData) -> void:
	if key.is_empty() or data == null or data.relay_ts < 0.0:
		return
	var base_age_s := maxf(0.0, data.relay_newest_ts - data.relay_ts) if data.relay_newest_ts >= 0.0 else 0.0
	var e := {"kind": kind, "key": key, "src": "relay", "t": Time.get_ticks_msec(), "delivered": false,
		"history": true, "data": null, "relay_ts": data.relay_ts, "base_age_s": base_age_s}
	if _audience_history_age_s(e) > AUDIENCE_HISTORY_MAX_AGE_S:
		return
	e["hid"] = _next_audience_hid()
	_audience_recent.append(e)
	while _audience_recent.size() > AUDIENCE_DEDUPE_MAX:
		_audience_recent.remove_at(0)


# Puts a history entry used up by a Twitcher copy back (see _route_audience)
# for the one Twitcher copy still owed, unless it has expired. `live` is the
# relay's copy (live or replayed) that paired with that Twitcher copy: the
# entry is dated to it when newer (its relay_ts, held from now), because the
# owed copy may be Twitcher's copy of that event, which arrives within seconds
# of it, even when the backlog event's own age limit runs out first. Kept in
# arrival order.
func _restore_audience_history(h: Dictionary, live: RSTwitchEventData = null) -> void:
	if h.is_empty():
		return
	var e: Dictionary = h.duplicate()
	if live != null and live.relay_ts > float(h["relay_ts"]):
		e["relay_ts"] = live.relay_ts
		# A replayed relay copy is judged like a new history entry: by its age
		# within the backlog until ready (about 0 for a live copy).
		e["base_age_s"] = maxf(0.0, live.relay_newest_ts - live.relay_ts) if live.relay_newest_ts >= 0.0 else 0.0
		e["t"] = Time.get_ticks_msec()
	if _audience_history_age_s(e) > AUDIENCE_HISTORY_MAX_AGE_S:
		return
	e["hid"] = _next_audience_hid() # a new entry: no Twitcher copy lists it
	var at := _audience_recent.size()
	for i in _audience_recent.size():
		if int(_audience_recent[i]["t"]) > int(e["t"]):
			at = i
			break
	_audience_recent.insert(at, e)
	while _audience_recent.size() > AUDIENCE_DEDUPE_MAX:
		_audience_recent.remove_at(0)


func _next_audience_hid() -> int:
	_audience_hid_next += 1
	return _audience_hid_next


# `via_history`: the history entry this (Twitcher, delivered) copy used up;
# marks the entry as via_history, from now (via_t; see _prune_audience,
# _route_audience). Returns the entry ({} when not remembered: no key).
func _remember_audience(kind: String, key: String, src: String, data: RSTwitchEventData, delivered: bool,
		via_history: Dictionary = {}) -> Dictionary:
	if key.is_empty():
		return {}
	var e := {"kind": kind, "key": key, "src": src, "t": Time.get_ticks_msec(),
		"delivered": delivered, "data": data}
	if not via_history.is_empty():
		e["via_history"] = via_history
		e["via_t"] = e["t"]
	_audience_recent.append(e)
	while _audience_recent.size() > AUDIENCE_DEDUPE_MAX:
		_audience_recent.remove_at(0)
	return e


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
		# settings.tres exists but could not be read, and the defaults are now in
		# memory: keep the file, back it up and refuse every save this session.
		loader.quarantine_unreadable_settings()
	elif settings != null and not settings.migrated_keys.is_empty():
		# An older settings.tres with renamed keys (RSSettings.LEGACY_RENAMED_KEYS):
		# their values are already in the new properties. Save once (debounced)
		# so the file holds the new keys; nothing is reset. Names only, no values.
		_log.i("Settings: migrated renamed key(s) %s; saving them under the new names." % ", ".join(settings.migrated_keys))
		mark_settings_dirty()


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
