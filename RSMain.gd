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
# Viewer credit banner for cheers, power-ups and extension purchases (RSThanks).
var thanks: RSThanks
# Group goal bar for the relay's "goal" / "goal_unlocked" frames (RSGoalBar).
var goal_bar: RSGoalBar
# Goal unlock effects ("chaos" bundle / celebration) and the top contributor
# thank-you, hooked to RSGoalBar.unlock_moment (RSGoalUnlock).
var goal_unlock: RSGoalUnlock

# Control nodes
@onready var btn_floating_menu: RSFloatingMenu = %btn_floating_menu
@onready var manadono_snow: ColorRect = %manadono_snow

# Panels
@onready var pnl_welcome: PanelWelcome = %pnl_welcome
@onready var pnl_notifications: PanelContainer = %pnl_notifications
@onready var pnl_chat: RSPnlChat = %pnl_chat
@onready var pnl_settings: RSPnlSettings = %pnl_settings
@onready var pnl_summary: PnlSummary = %pnl_summary
@onready var win_config: RSWinConfig = %win_config
@onready var alert_scene: RSAlertOverlay = %alert_scene
@onready var physic_scene: RSPhysicsScene = %physics_scene

var wheel_of_random: RSWheelOfRandom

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
	#pnl_welcome,
]


signal all_started

# ============================ OVERLAY GATE ====================================
# Startup rule: on launch only the config window is visible. The overlay (every
# widget, alert, banner, effect and sound in the main window) stays inactive
# until the user closes the config window the first time (enter_overlay_mode,
# which win_config.close_requested calls). Reopening the config later does NOT
# pause the overlay again (first launch gate only), so paid events mid-stream
# are never lost because the streamer flipped a setting.
# While inactive:
#   - render gate: the main window draws no 2D at all (_apply_overlay_render_gate);
#   - one-shot event entries (alerts, banners, effects, slots, chat commands...)
#     call overlay_gate(kind) and drop the event when it returns false. Nothing
#     is queued, so nothing bursts out on close; paid relay events are marked
#     seen and not replayed;
#   - state (goal bar progress, summary, relay cursor, dedupe sets) keeps
#     updating, and widgets that show state redraw on overlay_activated.
# New overlay widgets must respect this: draw state only while overlay_active,
# redraw on overlay_activated, and gate one-shot entries with overlay_gate().

## Emitted once, when the config window is first closed and the overlay goes live.
signal overlay_activated
## False from boot until the config window is first closed (see above).
var overlay_active := false
## One-shot events dropped while the overlay was inactive, by kind (StringName).
var overlay_drops: Dictionary = {}
# Kinds already logged during the current inactive period (one line each).
var _overlay_drop_logged: Dictionary = {}
# Root viewport canvas_cull_mask to restore when the overlay activates.
var _overlay_cull_mask_saved: int = -1

# ================================ INIT ========================================
func _ready() -> void:
	# RSBoot (the first autoload) found a stale or missing import cache and is
	# repairing it and restarting, or quitting with an error: do nothing (no
	# settings load, no saves, no Twitch or relay).
	var boot: Node = get_node_or_null(^"/root/RSBoot")
	if boot != null and boot.get(&"boot_ok") == false:
		return
	print_rich("[color=]=================================== RIDICULOUS STREAM STARTED ===================================")
	_tmr_settings_save = Timer.new()
	_tmr_settings_save.name = &"tmr_settings_save"
	_tmr_settings_save.one_shot = true
	_tmr_settings_save.wait_time = SETTINGS_SAVE_DELAY_S
	_tmr_settings_save.process_mode = Node.PROCESS_MODE_ALWAYS
	_tmr_settings_save.timeout.connect(_flush_settings_save)
	add_child(_tmr_settings_save)
	load_settings()
	await welcome_panel_check()
	
	setup_mouse_passthrough()
	start_everything()


func welcome_panel_check() -> void:
	# Welcome menu temporarily disabled — skip the show path and always hide.
	# This matches the existing returning-user path (should_show() == false).
	#if pnl_welcome.should_show():
		#get_window().always_on_top = false
		#RSUtl.fit_and_center_window_to_display(get_window())
		#btn_floating_menu.hide()
		#pnl_welcome.start()
		#await pnl_welcome.completed
		#settings.welcome_version = ProjectSettings.get_setting("application/config/version")
		#save_settings()

	pnl_welcome.hide()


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

	twitcher.start()
	# Bring the nivek relay up before the cheer consumers (custom, summary_mng)
	# connect, so cheer_source() resolves to it when it is configured.
	nivek_relay = RSNivekRelay.new()
	nivek_relay.name = &"RSNivekRelay"
	add_child(nivek_relay)
	nivek_relay.start()
	user_mng.start()
	# Split out of RSCustom. Created before custom.start() so its forwarders
	# always resolve, and started right after it: the relay's slots_spun hookup
	# and the deferred cheer / slots asset loads happen where RSCustom.start()
	# used to do them, in the same order.
	event_alerts = RSEventAlerts.new()
	event_alerts.name = &"RSEventAlerts"
	$Modules.add_child(event_alerts)
	cheer = RSCheer.new()
	cheer.name = &"RSCheer"
	$Modules.add_child(cheer)
	slots = RSSlots.new()
	slots.name = &"RSSlots"
	$Modules.add_child(slots)
	thanks = RSThanks.new()
	thanks.name = &"RSThanks"
	$Modules.add_child(thanks)
	goal_bar = RSGoalBar.new()
	goal_bar.name = &"RSGoalBar"
	$Modules.add_child(goal_bar)
	goal_unlock = RSGoalUnlock.new()
	goal_unlock.name = &"RSGoalUnlock"
	$Modules.add_child(goal_unlock)
	custom.start()
	cheer.start()
	slots.start()
	thanks.start()
	goal_bar.start()
	goal_unlock.start()
	vetting.start()
	shoutout_mng.start()
	# noOBS temporarily disabled — leave the module wired but do not connect.
	#if settings.obs_use_module:
		#no_obs_ws.start()
	btn_floating_menu.start()
	physic_scene.start()
	pnl_notifications.start()
	alert_scene.start()
	win_config.start()
	summary_mng.start()
	
	for pnl: Control in pnls_to_start:
		if pnl.has_method("start"):
			pnl.start()

	# Config-first: open showing the config menu on an ordinary window; apply the
	# transparent overlay only when the config is closed, and remove it again
	# whenever the config is reopened. See enter_config_mode/enter_overlay_mode.
	win_config.close_requested.connect(enter_overlay_mode)
	# Boot window is 1920x1080 with a title bar (project.godot); on smaller
	# screens it overflowed. Shrink it to the usable screen area and center it,
	# and center the config window. Overlay mode resizes to full screen later.
	RSUtl.fit_and_center_window_to_display(get_window())
	RSUtl.fit_and_center_window_to_display(win_config)
	win_config.note_boot_fit()
	enter_config_mode()

	all_started.emit()


## The overlay gate for one-shot events (alerts, banners, effects, slots spins,
## chat commands...). True while the overlay is active. Otherwise the event is
## dropped: counted in overlay_drops[kind], one log line per kind until the
## overlay activates. Call it at the event's entry, after any dedupe bookkeeping,
## and return when it is false. Never queue the event for later.
func overlay_gate(kind: StringName) -> bool:
	if overlay_active:
		return true
	overlay_drops[kind] = int(overlay_drops.get(kind, 0)) + 1
	if not _overlay_drop_logged.has(kind):
		_overlay_drop_logged[kind] = true
		_log.i("overlay inactive (config window open): dropping '%s' events until it is closed" % kind)
	return false


# Sets overlay_active and applies the render gate. Only ever goes true (first
# launch gate), see the OVERLAY GATE notes at the top.
func _activate_overlay() -> void:
	if overlay_active:
		return
	overlay_active = true
	_apply_overlay_render_gate()
	if not _overlay_drop_logged.is_empty():
		var parts: PackedStringArray = []
		for kind: StringName in _overlay_drop_logged:
			parts.append("%s x%d" % [kind, int(overlay_drops.get(kind, 0))])
		_log.i("overlay active; dropped while the config window was open: %s" % ", ".join(parts))
	_overlay_drop_logged.clear()
	_log.i("overlay active")
	overlay_activated.emit()


## Render gate: while the overlay is inactive the main window draws no 2D at all
## (canvas_cull_mask 0 culls every CanvasItem, CanvasLayers included), so even
## nodes outside the gated modules (physics bodies, notifications, panels) stay
## invisible. The config window is a native sub-window with its own viewport and
## is not affected. When it is embedded in this viewport instead (headless, or a
## platform without sub-windows) culling would hide it too, so the cull is
## skipped there and only the per-event gate applies.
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


## Config mode: an ordinary opaque window showing the config menu, overlay removed.
## The app boots into this; reopened via the floating-menu settings button.
## At boot the overlay is still inactive (render gate on, one-shots dropped);
## a reopen later leaves it active (first launch gate only).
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
	win_config.show()
	_log.i("config mode: overlay %s + passthrough; config shown" % ("live" if overlay_active else "inactive"))


## Overlay mode: the transparent, click-through desktop overlay; config hidden.
## Entered when the config menu is closed (win_config.close_requested); the
## first time, this is what activates the overlay (see overlay_gate).
func enter_overlay_mode() -> void:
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


## Re-points the cheer consumers at whatever cheer_source() now returns.
## RSCustom and RSSummaryMng bind once in their own start(), so a device token
## entered after boot would otherwise leave cheers on the path that was live at
## startup. Idempotent: safe to call whenever the relay is reconfigured.
func rebind_cheer_source() -> void:
	var active: Object = cheer_source()
	var consumers: Array[Callable] = [custom.on_cheered, summary_mng._on_cheered]
	for source: Object in [twitcher, nivek_relay]:
		if source == null:
			continue
		for consumer: Callable in consumers:
			var should_bind: bool = source == active
			var is_bound: bool = source.cheered.is_connected(consumer)
			if should_bind and not is_bound:
				source.cheered.connect(consumer)
			elif not should_bind and is_bound:
				source.cheered.disconnect(consumer)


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


func save_settings():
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
	if loader.save_settings() != OK:
		_settings_dirty = true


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


func quit():
	_log.i("Exiting...")

	# Don't save anything if we haven't finished configuring, the settings may be in a bad state
	#if !pnl_welcome.should_show():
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
