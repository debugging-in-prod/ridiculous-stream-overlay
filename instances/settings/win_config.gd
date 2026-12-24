extends Window
class_name RSWinConfig

## The channel whose chat and events the overlay connects to
## (RS.settings.broadcaster_name, filled in from the first sign-in). Lives in
## the Twitch app credentials drawer on the Start tab (row "Channel"; moved
## there from the top of the old single page by _build_twitch_credentials_controls).
@onready var lb_twitch_login: Label = %lb_twitch_login
## "Connect with Twitcher", or "Reconnect with Twitcher" once a sign-in is saved
## (refresh_twitch_button). The connect result shows briefly as the button's own
## text ("Connected!" green / "Connect failed: ..." red, show_twitch_result).
@onready var btn_connect_twitch: Button = %btn_connect_twitch
## Its status (env/file override, no token, relay state) is the tooltip
## (refresh_relay_status); there is no status label under it.
@onready var ln_device_token: LineEdit = %ln_device_token
## "Discord invite": the link !discord posts (RSSettings.discord_url), in the
## gc_media_fields grid on the Media & Chat tab ("Discord invite" caption to
## its left). Committed like the token: Enter, or the primary button; X while
## running drops an unsaved edit.
@onready var ln_discord_url: LineEdit = %ln_discord_url
@onready var gc_media_fields: GridContainer = %gc_media_fields
@onready var ck_chat_notifications: CheckButton = %ck_chat_notifications
@onready var ck_names_on_screen: CheckButton = %ck_names_on_screen
@onready var ck_event_alerts: CheckButton = %ck_event_alerts
@onready var hb_slots: HBoxContainer = %hb_slots
@onready var ck_slots_widget: CheckButton = %ck_slots_widget
@onready var ck_roulette_widget: CheckButton = %ck_roulette_widget
@onready var ck_kevin_channel_extras: CheckButton = %ck_kevin_channel_extras
## Primary button: "Save & Start Overlay" at launch, "Save & Return" once the
## overlay is running (refresh_primary_button). The only save button: it also
## commits the device token field (formerly "Save & Reconnect"). Pinned under
## the tabs (outside tabs), so it shows on every tab.
@onready var btn_primary: Button = %btn_primary
const PRIMARY_START_TEXT := "Save & Start Overlay"
const PRIMARY_RETURN_TEXT := "Save & Return"


#region Tabs
## The window is five tabs (TabContainer `tabs`) above the pinned primary
## button. Each tab page is a ScrollContainer (vertical AUTO, horizontal
## DISABLED) around its own VBoxContainer:
##   0 Start: Twitch app credentials drawer (client ID, secret, redirect URL,
##     channel), Connect with Twitcher, device token, chat notifications, names
##     on screen, follow / raid / sub alerts, Effects volume.
##   1 Widgets & Banners: slot machine (with its Sound toggle and volume in the
##     same row), roulette wheel, viewer thanks banner (Slots / Rewards,
##     position + Preview, duration, min Bits), group goal bar (position),
##     goal unlock effects, goal unlock thanks.
##   2 Media & Chat: Discord invite, custom sounds & videos drawer.
##   3 Interactions, three sections (RSConfigHeader captions): Power-ups
##     ("Turn Stream Off" + note: OBS settings are in Advanced; "A mullion
##     beanz" and "Jumpscare" side by side), Effects (Beans, Grenades, Fart,
##     Cheer in two columns), Channel Extras (Kevin channel extras).
##   4 Advanced: OBS WebSocket v5 drawer (host, port, password), OBS scene &
##     source names drawer (RSSettings.OBS_NAME_DEFAULTS), Toggle Debug View,
##     Diagnostics (Share diagnostics toggle + note, Send diagnostics + status).
## Fixed size: the window gets one height before it is first shown
## (fit_to_content: CONFIG_WINDOW_HEIGHT, or more only if the tallest tab with
## every drawer collapsed needs it) and never changes after. The TabContainer's
## minimum size counts every tab (use_hidden_tabs_for_min_size), and a page's
## minimum height does not depend on its content (vertical AUTO), so switching
## tabs or opening a drawer never changes any minimum size outside the page:
## an open drawer scrolls inside its own tab. The Window has wrap_controls off,
## so nothing inside could resize it anyway (smoke checks config_tabs and
## config_shown_once).
## Height lock: once fitted (fit_to_content, before the window is shown)
## min_size.y and max_size.y are both that height and min_size.x is the fitted
## width, so the user can drag the window wider (and back) but not narrower
## than fitted, nor taller or shorter (lock_height).
##
## Tab bar spacing (smoke check config_tab_spacing): the gap left of the first
## tab, every gap between two tabs and the gap right of the last tab, all
## measured against the tab bar background (the TabContainer's width), are the
## same. The config theme's tabbar_background (win_config_theme.tres; its
## 9 px top margin is the space above the tabs) has 4 px side margins and the engine
## default side_margin is 8 with no tab separation, which put "Start" 12 px in
## while the tabs touched each other. Now the TabContainer gets its own copy of
## that style with no left margin, side_margin = the left gap, tab_separation =
## the gap between tabs and the style's right margin = the right gap (so the
## right gap counts in the minimum width too). The gaps split the width the
## titles leave free in six (update_tab_gaps), so they follow the window width
## as it is dragged; integer pixels can leave the outer two up to 2 px off the
## inner ones, never less than TAB_GAP. fit_to_content makes the window at
## least wide enough for every title uncut with TAB_GAP gaps, so at the fitted
## width all six gaps are exactly TAB_GAP.
const TAB_START := 0
const TAB_WIDGETS := 1
const TAB_MEDIA := 2
const TAB_INTERACTIONS := 3
const TAB_ADVANCED := 4
const TAB_TITLES: Array[String] = ["Start", "Widgets & Banners", "Media & Chat", "Interactions", "Advanced"]
## Target window height (about half the old single page, ~1094 px).
const CONFIG_WINDOW_HEIGHT := 560
## Upper bound the smoke check config_tabs holds the measured height to: if the
## tallest tab ever needs more than this, the layout has outgrown the tabbed
## design and a tab needs splitting.
const CONFIG_WINDOW_MAX_HEIGHT := 640
@onready var tabs: TabContainer = %tabs
@onready var vb_start: VBoxContainer = %vb_start
@onready var vb_widgets: VBoxContainer = %vb_widgets
@onready var vb_media: VBoxContainer = %vb_media
@onready var vb_interactions: VBoxContainer = %vb_interactions
@onready var vb_advanced: VBoxContainer = %vb_advanced
## Smallest gap around and between the tabs (see the Tabs region notes); also
## the gap at the fitted width.
const TAB_GAP := 8
## Width bound used for max_size.x by lock_height: far wider than any display,
## so it never stops a horizontal drag. Godot 4.6 treats max_size as unset
## unless both axes are >= min_size (Window._validate_limit_size), so x = 0
## would drop the height lock too. The engine clamps it to the renderer's
## maximum viewport size (still far wider than any screen).
const CONFIG_WINDOW_MAX_WIDTH := 16384
## The TabContainer's own tabbar_background (a copy of the theme's with no
## left margin; its right margin is the right gap). Built in _setup_tab_gaps.
var _tabbar_bg: StyleBox
## min_size from the scene, restored by unlock_height.
var _base_min_size := Vector2i.ZERO
var _updating_tab_gaps := false


func _setup_tabs() -> void:
	for i: int in mini(TAB_TITLES.size(), tabs.get_tab_count()):
		tabs.set_tab_title(i, TAB_TITLES[i])
	tabs.current_tab = TAB_START
	_setup_tab_gaps()


func _setup_tab_gaps() -> void:
	tabs.tab_alignment = TabBar.ALIGNMENT_LEFT
	var base: StyleBox = tabs.get_theme_stylebox(&"tabbar_background")
	if base != null:
		_tabbar_bg = base.duplicate() as StyleBox
	else:
		_tabbar_bg = StyleBoxEmpty.new()
	_tabbar_bg.content_margin_left = 0.0
	_tabbar_bg.content_margin_right = float(TAB_GAP)
	tabs.add_theme_stylebox_override(&"tabbar_background", _tabbar_bg)
	_apply_tab_gaps(TAB_GAP, TAB_GAP, TAB_GAP)
	# Follow the width: the window's size (a drag, the fit before it is shown),
	# the TabContainer's own size and the outer vertical scrollbar showing or
	# hiding (it narrows the content on a small display).
	size_changed.connect(update_tab_gaps)
	tabs.resized.connect(update_tab_gaps)
	scr_config.get_v_scroll_bar().visibility_changed.connect(update_tab_gaps)


## Width the tab bar background gets (the TabContainer's width), derived from
## the window size like scroll_viewport_width(), so it holds before layout,
## while the window is hidden and right after a resize, before the containers
## sort again.
func tab_bar_target_width() -> float:
	var mrg := get_node(^"pnl_config/scr/mrg") as MarginContainer
	return scroll_viewport_width() - mrg.get_theme_constant(&"margin_left") - mrg.get_theme_constant(&"margin_right")


## Sum of the visible tabs' widths (title + tab style padding), as the TabBar
## lays them out. Doesn't depend on the gaps.
func tab_titles_width() -> int:
	var bar := tabs.get_tab_bar()
	var w: int = 0
	for i: int in bar.tab_count:
		if not bar.is_tab_hidden(i):
			w += roundi(bar.get_tab_rect(i).size.x)
	return w


func _visible_tab_count() -> int:
	var bar := tabs.get_tab_bar()
	var n: int = 0
	for i: int in bar.tab_count:
		if not bar.is_tab_hidden(i):
			n += 1
	return n


## Splits the width the tab titles leave free into equal gaps: left of the
## first tab, between tabs and right of the last (see the Tabs region notes).
## Each is at least TAB_GAP; when even that doesn't fit (window dragged or
## fitted narrower than the titles need) the outer scroll container scrolls
## sideways, as before.
func update_tab_gaps() -> void:
	if _updating_tab_gaps or _tabbar_bg == null or not is_instance_valid(tabs) or scr_config == null:
		return
	var n: int = _visible_tab_count()
	if n == 0:
		return
	_updating_tab_gaps = true
	var free_w: int = floori(tab_bar_target_width()) - tab_titles_width()
	var sep: int = maxi(TAB_GAP, roundi(free_w / float(n + 1)))
	var rest: int = free_w - sep * (n - 1)
	var left: int = maxi(TAB_GAP, floori(rest / 2.0))
	var right: int = maxi(TAB_GAP, rest - left)
	_apply_tab_gaps(left, sep, right)
	_updating_tab_gaps = false


## Sets the three gaps, touching only what changed (each change is a theme
## change of the TabContainer).
func _apply_tab_gaps(left: int, sep: int, right: int) -> void:
	if not tabs.has_theme_constant_override(&"side_margin") or tabs.get_theme_constant(&"side_margin") != left:
		tabs.add_theme_constant_override(&"side_margin", left)
	if not tabs.has_theme_constant_override(&"tab_separation") or tabs.get_theme_constant(&"tab_separation") != sep:
		tabs.add_theme_constant_override(&"tab_separation", sep)
	if not is_equal_approx(_tabbar_bg.content_margin_right, float(right)):
		_tabbar_bg.content_margin_right = float(right)


## The gaps as laid out now, in pixels: [left of the first tab, each gap
## between two tabs..., right of the last tab], against the tab bar background
## (the TabContainer's rect). Used by the smoke check config_tab_spacing.
func tab_gaps() -> PackedFloat32Array:
	var out := PackedFloat32Array()
	var bar := tabs.get_tab_bar()
	var x0: float = bar.position.x
	var prev_end: float = 0.0
	var first := true
	for i: int in bar.tab_count:
		if bar.is_tab_hidden(i):
			continue
		var r: Rect2 = bar.get_tab_rect(i)
		out.append(x0 + r.position.x if first else r.position.x - prev_end)
		prev_end = r.end.x
		first = false
	if not first:
		out.append(tabs.size.x - (x0 + prev_end))
	return out


## Locks the height to the current one (min_size.y = max_size.y = size.y) and
## lets the width grow but not shrink below the fitted width (min_size.x =
## size.x, so a drag narrower can't clip the tab bar; max_size.x
## CONFIG_WINDOW_MAX_WIDTH). Changing the limits to the current size doesn't
## resize the window. Called by fit_to_content (before the window is shown)
## and by RSMain after its one decorations re-fit.
func lock_height() -> void:
	min_size = Vector2i(size.x, size.y)
	max_size = Vector2i(maxi(CONFIG_WINDOW_MAX_WIDTH, size.x), size.y)


## Back to the scene's limits (min_size from the scene, no max_size), so a
## fit to the screen may shrink the height again (RSMain's decorations re-fit,
## fit_to_content).
func unlock_height() -> void:
	max_size = Vector2i.ZERO
	min_size = _base_min_size


func is_height_locked() -> bool:
	return min_size.y == size.y and max_size.y == size.y and max_size.x > size.x


## The tab pages (ScrollContainers), in tab order.
func tab_pages() -> Array[ScrollContainer]:
	var out: Array[ScrollContainer] = []
	for i: int in tabs.get_tab_count():
		out.append(tabs.get_tab_control(i) as ScrollContainer)
	return out


## The content box of tab `i` (the page's only child), or null.
func tab_content(i: int) -> Control:
	var page := tabs.get_tab_control(i)
	if page == null:
		return null
	for c: Node in page.get_children():
		if c is Control:
			return c as Control
	return null


## Index of the tab holding `node`, or -1 (e.g. the primary button).
func tab_index_of(node: Node) -> int:
	var n: Node = node
	while n != null and n.get_parent() != tabs:
		n = n.get_parent()
	return tabs.get_tab_idx_from_control(n as Control) if n is Control else -1


func current_tab_index() -> int:
	return tabs.current_tab


## Shows tab `i` (as a click on its tab does).
func select_tab(i: int) -> void:
	tabs.current_tab = clampi(i, 0, tabs.get_tab_count() - 1)
#endregion


## Built in code (not in win_config.tscn): pnl_config/scr wraps the margin
## container, so the tabs and the primary button stay reachable by scrolling
## when RSUtl.fit_and_center_window_to_display shrinks the window on a small
## display. Both directions scroll only when the content doesn't fit. At the
## normal size it fits and neither scrollbar shows (the tabs scroll their own
## content, see the Tabs region).
var scr_config: ScrollContainer


func _init() -> void:
	# The config window is an ordinary opaque window, whatever the overlay does:
	# project.godot allows per-pixel transparency and the root is transparent, so
	# say it explicitly. Set here, before the native window is created.
	transparent = false
	transparent_bg = false
	# Hidden until RSMain shows it (enter_config_mode), so the native window is
	# first created at its final size (fit_to_content). Never resize the config
	# window while it is on screen at launch: a script resize of the shown native
	# window left a see-through strip between the title bar and the panel on
	# Wayland (regression from the late height fit, absent at 44d70fa, where the
	# window kept the size it was mapped with). No exceptions: the Twitch connect
	# result shows inside the fixed-width button (show_twitch_result), so nothing
	# ever needs a new window size.
	visible = false


func _ready() -> void:
	# close_requested (X) is handled by RSMain._on_config_close_requested: quit
	# before the overlay is started, back to the overlay without saving after.
	# pnl_config and scr have no "panel" style override (as at 44d70fa): they
	# draw the config window's own theme (win_config_theme.tres, set on this
	# Window in win_config.tscn, the dark slate + purple look). That theme only
	# styles this window: ui/ridiculous_stream_main.theme and the overlay's
	# widgets are untouched, and anything it leaves out (fonts) still comes from
	# the main theme on the RSMain root.
	_base_min_size = min_size
	_wrap_in_scroll()
	_setup_tabs()
	# Closing or hiding the window (X, Save & Start, Save & Return) drops the
	# Twitch connect result and its fade: the button reads its normal label.
	visibility_changed.connect(_on_visibility_changed_twitch_result)


func _wrap_in_scroll() -> void:
	var pnl := get_node(^"pnl_config") as PanelContainer
	var mrg := get_node(^"pnl_config/mrg") as MarginContainer
	scr_config = ScrollContainer.new()
	scr_config.name = &"scr"
	scr_config.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	scr_config.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_AUTO
	pnl.add_child(scr_config)
	# reparent() keeps the scene owner, so the %unique names stay valid.
	mrg.reparent(scr_config, false)
	mrg.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	mrg.size_flags_vertical = Control.SIZE_EXPAND_FILL


## How far a drawer's card reaches past the drawer body on each side. Less than
## the rows' 8 px separation and the pages' 8 px padding, so it never overlaps a
## neighbour or gets clipped.
const DRAWER_CARD_GROW := 4.0


## Draws the config theme's inset card (RSConfigCard "panel",
## win_config_theme.tres) behind an open drawer's body. Drawn, not a wrapping
## PanelContainer, so the card adds no minimum size and the window size stays
## exactly what it was.
func _add_drawer_card(body: Control) -> void:
	body.draw.connect(_draw_drawer_card.bind(body))


func _draw_drawer_card(body: Control) -> void:
	var sb: StyleBox = body.get_theme_stylebox(&"panel", &"RSConfigCard")
	if sb != null:
		body.draw_style_box(sb, Rect2(Vector2.ZERO, body.size).grow(DRAWER_CARD_GROW))


## Populates the controls from the saved settings. Called by RSMain.start_everything()
## rather than from _ready(): child _ready() runs before RSMain._ready(), so at that
## point RS.settings is still the in-memory default and has not been loaded from disk.
func start() -> void:
	ck_chat_notifications.set_pressed_no_signal(RS.settings.chat_notifications_enabled)
	ck_names_on_screen.set_pressed_no_signal(RS.settings.names_on_screen_enabled)
	ck_event_alerts.set_pressed_no_signal(RS.settings.event_alerts_enabled)
	ck_slots_widget.set_pressed_no_signal(RS.settings.slots_widget_enabled)
	ck_roulette_widget.set_pressed_no_signal(RS.settings.roulette_widget_enabled)
	ck_kevin_channel_extras.set_pressed_no_signal(RS.settings.kevin_channel_extras)
	# Sized to all of this by fit_to_content(), before the window is first shown.
	# Each builder puts its rows in its own tab (see the Tabs region).
	_setup_twitch_button()
	# Start tab, right above Connect with Twitcher.
	_build_twitch_credentials_controls()
	_build_settings_warning()
	# Widgets & Banners tab, in the slot machine toggle's row.
	_build_slots_sound_controls()
	# Widgets & Banners tab, below the slots / roulette toggles.
	_build_thanks_controls()
	_build_goal_bar_controls()
	_build_goal_unlock_controls()
	# Interactions tab (Turn Stream Off Power-up toggle) and Advanced tab (OBS
	# drawer).
	_build_turn_stream_off_controls()
	# Interactions tab: the Power-ups / Effects / Channel Extras sections (after
	# the Turn Stream Off toggle exists: it goes first under "Power-ups").
	_build_interactions_controls()
	# Advanced tab, below Toggle Debug View.
	_build_diagnostics_controls()
	# Start tab, last row.
	_build_effects_volume_controls()
	# Media & Chat tab, below the Discord invite.
	_build_custom_media_controls()
	ln_device_token.text = RS.settings.nivek_device_token
	ln_discord_url.text = RS.settings.discord_url
	if RS.nivek_relay:
		RS.nivek_relay.status_changed.connect(refresh_relay_status)
	refresh_relay_status()
	# Reflect the Twitch connection: which login's chat we'll subscribe to
	# (RS.settings.broadcaster_name -- see RSTwitcher.apply_chat_identity) and,
	# in the button text, whether a sign-in is saved. connected_to_twitch /
	# connect_failed also fire for the connect at Start (auto_connect or a saved
	# sign-in); the button shows their result only while this window is open.
	RS.twitcher.connected_to_twitch.connect(_on_twitch_connected)
	RS.twitcher.connect_failed.connect(_on_twitch_connect_failed)
	refresh_twitch_identity()
	refresh_twitch_button()
	refresh_for_mode()


#region Primary button / close
## Primary button text for the current mode, plus the Twitch button and the
## device token tooltip (which read differently before and after Start).
## RSMain.enter_config_mode calls it.
func refresh_for_mode() -> void:
	if not is_node_ready():
		return
	refresh_relay_status()
	refresh_twitch_button()
	load_obs_fields()
	load_obs_name_fields()
	load_twitch_credential_fields()
	refresh_diagnostics_controls()
	if ck_custom_media_agree != null:
		ck_custom_media_agree.set_pressed_no_signal(RS.settings.custom_media_copyright_agreed)
		_refresh_custom_media_gate()
		refresh_custom_media_list()
	btn_primary.text = PRIMARY_RETURN_TEXT if RS.overlay_active else PRIMARY_START_TEXT
	btn_primary.tooltip_text = "Saves the settings and returns to the running overlay." if RS.overlay_active \
		else "Saves the settings, closes this window and starts the overlay (Twitch, the relay and every effect)."


func _on_btn_primary_pressed() -> void:
	save_and_start()


## "Save & Start Overlay" / "Save & Return": saves the settings (RS.save_settings,
## through apply_device_token when the token field changed, which also
## reconnects a running relay), closes this window and enters overlay mode. The
## first time, that starts the overlay (RSMain._activate_overlay).
func save_and_start() -> void:
	# Written by the save below (one save for all of these fields).
	_take_discord_url()
	# New Twitch app credentials apply at the next sign-in/connect
	# (RSTwitcher.apply_credentials); nothing reconnects here.
	_take_twitch_credentials()
	var obs_changed: bool = _take_obs_fields()
	# OBS names are read when an action runs: nothing to reconnect.
	_take_obs_name_fields()
	var was_active: bool = RS.overlay_active
	if ln_device_token.text.strip_edges() != RS.settings.nivek_device_token:
		apply_device_token()
	else:
		RS.save_settings()
	# Hiding the window drops a Twitch connect result that is still fading
	# (_on_visibility_changed_twitch_result). The call after is a no-op safety net.
	RS.enter_overlay_mode()
	clear_twitch_result()
	# "Save & Return" with new OBS settings: reconnect with them (only while a
	# Turn Stream Off toggle is on). The first Start connects in
	# RSMain._start_sources.
	if was_active and obs_changed:
		RS.no_obs_ws.sync_turn_stream_off_connection(true)


## X while the overlay is running: what was not saved is dropped. The device
## token field goes back to the saved token. (Toggles write RS.settings when
## clicked and are saved by the debounced autosave, as before.)
func discard_unsaved() -> void:
	ln_device_token.text = RS.settings.nivek_device_token
	ln_discord_url.text = RS.settings.discord_url
	load_obs_fields()
	load_obs_name_fields()
	load_twitch_credential_fields()
	if ln_custom_media_name != null:
		ln_custom_media_name.text = ""
#endregion


func toggle() -> void:
	if visible:
		hide()
	else:
		refresh_relay_status()
		popup_centered()


#region Twitch connection
const TWITCH_CONNECT_TEXT := "Connect with Twitcher"
const TWITCH_RECONNECT_TEXT := "Reconnect with Twitcher"
const TWITCH_RESULT_OK_TEXT := "Connected!"
const TWITCH_RESULT_ERROR_PREFIX := "Connect failed: "
## The connect result is the button's own text, in green (success) or red
## (failure); its font colour fades from that into the button's normal font
## colour over this long, then the button reads its normal label again.
const TWITCH_RESULT_FADE_S := 3.0
## The theme has no success/error colours; a readable green and red on the
## button (same kind of fixed tint as lb_settings_warning).
const TWITCH_RESULT_OK_COLOR := Color(0.45, 0.88, 0.5)
const TWITCH_RESULT_ERROR_COLOR := Color(1.0, 0.47, 0.42)
## The button font colours the result tints: every state but disabled, so the
## result reads the same under hover, press and focus, and the disabled look
## (while a connect runs) stays the theme's. Removed again when the result ends.
const TWITCH_RESULT_COLOR_NAMES: Array[StringName] = [&"font_color", &"font_hover_color",
	&"font_pressed_color", &"font_hover_pressed_color", &"font_focus_color"]

## The result the button shows now ("" while it shows its normal label).
var twitch_result_text: String = ""
var twitch_result_ok := false
## The result's fade (null when no result is showing).
var twitch_result_tween: Tween
## How far the fade is: 0 = the full green/red, 1 = the theme's colours.
var twitch_result_fade: float = 1.0
var _twitch_result_from := Color.WHITE
## StringName -> Color: the theme's own colour for each of
## TWITCH_RESULT_COLOR_NAMES, read before the result tinted them.
var _twitch_result_to: Dictionary = {}
var _twitch_connecting := false


func _on_btn_connect_twitch_pressed() -> void:
	if _twitch_connecting:
		return
	_twitch_connecting = true
	clear_twitch_result()
	# Credentials typed into the drawer are what this sign-in uses: commit them
	# first (saved only when one changed).
	if _take_twitch_credentials():
		RS.save_settings()
	btn_connect_twitch.disabled = true
	var ok: bool = false
	if RS.overlay_active:
		# connect_to_twitch() applies the chat identity, runs the OAuth setup, and
		# (via the fix in RSTwitcher) subscribes to channel.chat.message for the
		# chat notifications and summary. It is idempotent enough to re-run from this button.
		ok = await RS.twitcher.connect_to_twitch()
	else:
		# Before the overlay is started: sign in only. EventSub and chat start
		# with the overlay (RSTwitcher.start, which then connects).
		ok = await RS.twitcher.authorize()
	_twitch_connecting = false
	btn_connect_twitch.disabled = false
	refresh_twitch_identity()
	if ok:
		show_twitch_result(TWITCH_RESULT_OK_TEXT, true)
	else:
		show_twitch_result(twitch_error_text(RS.twitcher.last_connect_error), false)


## "Connect failed: <reason>", one short line (the reason comes from
## RSTwitcher and never holds a token or secret). The button cuts what doesn't
## fit with an ellipsis; the full text is in its tooltip while it shows.
static func twitch_error_text(reason: String) -> String:
	var r := reason.strip_edges()
	if r.is_empty():
		r = "unknown error"
	return TWITCH_RESULT_ERROR_PREFIX + r.left(60)


## Connect at Start or from elsewhere while this window is open: same result
## as the button's. The button's own attempt shows its result itself.
func _on_twitch_connected() -> void:
	refresh_twitch_button()
	if not _twitch_connecting:
		show_twitch_result(TWITCH_RESULT_OK_TEXT, true)


func _on_twitch_connect_failed(reason: String) -> void:
	refresh_twitch_button()
	if not _twitch_connecting:
		show_twitch_result(twitch_error_text(reason), false)


## The button's normal label: "Reconnect with Twitcher" once a sign-in is saved
## (user://auth.conf) or was made this session, "Connect with Twitcher"
## otherwise (RSTwitcher.has_saved_sign_in).
func twitch_button_label() -> String:
	return TWITCH_RECONNECT_TEXT if RS.twitcher.has_saved_sign_in() else TWITCH_CONNECT_TEXT


## The button text: the connect result while one shows, else the normal label.
## The tooltip says what the button does now (and holds the full error text
## while an error shows, since the button may cut it).
func refresh_twitch_button() -> void:
	# Also called when the window hides (clear_twitch_result), which can happen
	# while the app shuts down and RS.twitcher is already gone.
	if not is_node_ready() or not is_instance_valid(RS.twitcher):
		return
	var showing: bool = is_twitch_result_showing()
	btn_connect_twitch.text = twitch_result_text if showing else twitch_button_label()
	var tip: String = "Reconnects Twitch chat and events." if RS.overlay_active \
		else "Signs in to Twitch. Chat and events connect when the overlay starts."
	# The signed-in channel, so it shows on hover without opening the drawer.
	var channel: String = twitch_channel_tooltip_line()
	if not channel.is_empty():
		tip += "\n" + channel
	if RS.twitcher.sign_in_reset_pending:
		tip += "\nThe Twitch application changed: this signs in again with the new one."
	if RS.twitcher.sign_in_reset_marker_failed:
		tip += "\nThe note that clears the old sign-in at restart could not be saved yet; it is retried at the next save."
	if showing and not twitch_result_ok:
		tip = twitch_result_text + "\n" + tip
	btn_connect_twitch.tooltip_text = tip


## "Channel: <login>" for the Connect button's tooltip: the channel whose chat
## and events the overlay connects to (RS.settings.broadcaster_name, filled in
## by the first sign-in, also shown in the credentials drawer's "Channel" row).
## Empty while no channel is known.
func twitch_channel_tooltip_line() -> String:
	var login: String = RS.settings.broadcaster_name.strip_edges() if RS.settings != null else ""
	return "" if login.is_empty() else "Channel: " + login


func is_twitch_result_showing() -> bool:
	return not twitch_result_text.is_empty()


## Makes the button's size independent of its text, so no label or result can
## move anything: one line, text that doesn't fit is cut with an ellipsis
## (clip_text / text_overrun_behavior also take the text out of the button's
## minimum width), and a fixed minimum width that fits the longest normal label
## (twitch_button_min_width). Its height is one font line plus the style
## padding, the same for every text. Called from start(), before
## fit_to_content() measures the window.
func _setup_twitch_button() -> void:
	var b := btn_connect_twitch
	b.autowrap_mode = TextServer.AUTOWRAP_OFF
	b.clip_text = true
	b.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	b.custom_minimum_size.x = twitch_button_min_width()


## Width that shows "Connect with Twitcher", "Reconnect with Twitcher" and
## "Connected!" uncut: the widest of them in the button's font plus the widest
## style padding, rounded up (+2 px of slack for font rounding).
func twitch_button_min_width() -> int:
	var b := btn_connect_twitch
	var font: Font = b.get_theme_font(&"font")
	var font_size: int = b.get_theme_font_size(&"font_size")
	var text_w: float = 0.0
	for t: String in [TWITCH_CONNECT_TEXT, TWITCH_RECONNECT_TEXT, TWITCH_RESULT_OK_TEXT]:
		text_w = maxf(text_w, font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x)
	var pad: float = 0.0
	for sb: StringName in [&"normal", &"hover", &"pressed", &"hover_pressed", &"disabled", &"focus"]:
		if b.has_theme_stylebox(sb):
			pad = maxf(pad, b.get_theme_stylebox(sb).get_minimum_size().x)
	return ceili(text_w + pad) + 2


## Shows `text` as the button's own text, green when `ok`, red otherwise, then
## fades its font colour into the button's normal font colour over
## TWITCH_RESULT_FADE_S, then the button reads its normal label again
## (_on_twitch_result_faded). Only the text and font colours change: the
## button's size doesn't depend on its text (_setup_twitch_button), so nothing
## moves and the window is never resized. Not shown while this window is hidden.
## A result replacing one that is showing restarts the fade.
func show_twitch_result(text: String, ok: bool) -> void:
	clear_twitch_result()
	if not visible or not is_node_ready():
		return
	var b := btn_connect_twitch
	# No overrides now (clear_twitch_result), so these are the theme's colours.
	_twitch_result_to.clear()
	for n: StringName in TWITCH_RESULT_COLOR_NAMES:
		_twitch_result_to[n] = b.get_theme_color(n)
	_twitch_result_from = TWITCH_RESULT_OK_COLOR if ok else TWITCH_RESULT_ERROR_COLOR
	twitch_result_text = text
	twitch_result_ok = ok
	set_twitch_result_fade(0.0)
	refresh_twitch_button()
	twitch_result_tween = b.create_tween()
	twitch_result_tween.tween_method(set_twitch_result_fade, 0.0, 1.0, TWITCH_RESULT_FADE_S)
	twitch_result_tween.tween_callback(_on_twitch_result_faded)


## Tints the button's font colours `t` of the way from the result colour (0) to
## the theme's (1). One bulk override, so the button gets one theme change.
func set_twitch_result_fade(t: float) -> void:
	twitch_result_fade = clampf(t, 0.0, 1.0)
	if _twitch_result_to.is_empty():
		return
	var b := btn_connect_twitch
	b.begin_bulk_theme_override()
	for n: StringName in TWITCH_RESULT_COLOR_NAMES:
		b.add_theme_color_override(n, _twitch_result_from.lerp(_twitch_result_to[n], twitch_result_fade))
	b.end_bulk_theme_override()


## The current colour of the button text (its font_color now).
func twitch_result_color() -> Color:
	return btn_connect_twitch.get_theme_color(&"font_color")


## End of the fade (the colours are the theme's by now): back to the normal
## label. The finishing tween is let go, not killed from inside its callback.
func _on_twitch_result_faded() -> void:
	twitch_result_tween = null
	_end_twitch_result()


## Drops the result at once (its fade stopped, the normal label and the
## theme's colours back). Hiding the window does this.
func clear_twitch_result() -> void:
	if twitch_result_tween != null and twitch_result_tween.is_valid():
		twitch_result_tween.kill()
	twitch_result_tween = null
	_end_twitch_result()


func _end_twitch_result() -> void:
	twitch_result_text = ""
	twitch_result_ok = false
	twitch_result_fade = 1.0
	_twitch_result_to.clear()
	if not is_node_ready():
		return
	var b := btn_connect_twitch
	b.begin_bulk_theme_override()
	for n: StringName in TWITCH_RESULT_COLOR_NAMES:
		b.remove_theme_color_override(n)
	b.end_bulk_theme_override()
	refresh_twitch_button()


func _on_visibility_changed_twitch_result() -> void:
	if not visible:
		clear_twitch_result()


## The "Channel" row's text before any channel is known.
const TWITCH_NO_CHANNEL_TEXT := "(none yet: set by your first sign-in)"


## Shows the Twitch login whose chat will be connected -- the broadcaster the
## overlay subscribes to (RS.settings.broadcaster_name) -- in the "Channel" row
## of the Twitch app credentials drawer.
func refresh_twitch_identity() -> void:
	if not is_node_ready():
		return
	var login: String = RS.settings.broadcaster_name
	lb_twitch_login.text = TWITCH_NO_CHANNEL_TEXT if login.is_empty() else login
	lb_twitch_login.tooltip_text = "The Twitch channel whose chat and events the overlay connects to. Filled in from your first sign-in; to change it, edit broadcaster_id / broadcaster_name in settings.tres."
	# The Connect button's tooltip names the channel too.
	refresh_twitch_button()


#endregion


#region Device token
func _on_ln_device_token_text_submitted(_new_text: String) -> void:
	apply_device_token()


## Saves the token; once the overlay is running, also reconnects the relay with
## it and re-points the cheer and redemption consumers (enabling the relay
## changes what RSMain.cheer_source() / redemption_source() return; follows
## need no rebind: RSMain routes them per event, and the restarted relay owns
## them only after its next ready frame). Before
## Start the relay is not running: it
## starts with the overlay and picks the saved token up then.
func apply_device_token() -> void:
	RS.settings.nivek_device_token = ln_device_token.text.strip_edges()
	# Written now rather than on the save-on-quit path: a token the user has just
	# pasted should survive a crash, and it is the one setting they cannot retype
	# from memory.
	RS.save_settings()
	if RS.overlay_active:
		if RS.nivek_relay:
			RS.nivek_relay.restart()
		RS.rebind_cheer_source()
		RS.rebind_redemption_source()
	refresh_relay_status()
	# Pairing (or unpairing) changes whether Send diagnostics can send.
	refresh_diagnostics_controls()


## The relay status is the device token field's tooltip (no label under the
## field, so it takes no layout space).
func refresh_relay_status() -> void:
	if not is_node_ready():
		return
	ln_device_token.tooltip_text = relay_status_text()


func relay_status_text() -> String:
	var relay: RSNivekRelay = RS.nivek_relay
	if relay == null:
		return "Relay unavailable."
	match relay.token_source():
		"unset":
			return "No device token set. Bits and overlay commands will not reach this overlay."
		"env":
			return "Using NIVEK_DEVICE_TOKEN from the environment, which overrides this field."
		"file":
			return "Using the token in nivek_relay.env, which overrides this field."
	if not relay.started:
		return "Device token for the peanutbudderbot relay."
	return "Relay connected." if relay.is_ready() else "Relay connecting..."
#endregion


#region Discord invite
func _on_ln_discord_url_text_submitted(_new_text: String) -> void:
	apply_discord_url()


## Saves the Discord invite field (trimmed) to RS.settings.discord_url now.
## Blank is kept as blank: !discord then posts nothing (RSCustom.discord).
func apply_discord_url() -> void:
	_take_discord_url()
	RS.save_settings()


## Copies the trimmed field into RS.settings.discord_url (no save) and shows
## the trimmed text. True when the setting changed.
func _take_discord_url() -> bool:
	var url: String = ln_discord_url.text.strip_edges()
	if ln_discord_url.text != url:
		ln_discord_url.text = url
	if url == RS.settings.discord_url:
		return false
	RS.settings.discord_url = url
	return true
#endregion


#region Overlay toggles
func _on_ck_chat_notifications_toggled(toggled_on: bool) -> void:
	RS.settings.chat_notifications_enabled = toggled_on
	RS.mark_settings_dirty()


func _on_ck_names_on_screen_toggled(toggled_on: bool) -> void:
	RS.settings.names_on_screen_enabled = toggled_on
	RS.mark_settings_dirty()


func _on_ck_event_alerts_toggled(toggled_on: bool) -> void:
	RS.settings.event_alerts_enabled = toggled_on
	RS.mark_settings_dirty()


## Slot machine widget for nivek "slots" spins (RSSettings.slots_widget_enabled).
func _on_ck_slots_widget_toggled(toggled_on: bool) -> void:
	RS.settings.slots_widget_enabled = toggled_on
	RS.mark_settings_dirty()


# Slots sound (RSSlots): the "Sound" toggle and a volume slider with its "NN%"
# readout, built in code to the right of "Slot machine widget" in the same row
# (hb_slots). Not a row of their own: this tab is the one that sets the window's
# height, which must not grow. Like the toggles, applied at once (also to a spin
# that is playing) and saved by the debounced autosave.
var ck_slots_sound: CheckButton
var sl_slots_volume: HSlider
var lb_slots_volume_value: Label


func _build_slots_sound_controls() -> void:
	if ck_slots_sound != null:
		return
	var pct: int = RSSfx.clamp_percent(RS.settings.slots_volume_percent)
	ck_slots_sound = CheckButton.new()
	ck_slots_sound.name = &"ck_slots_sound"
	ck_slots_sound.text = "Sound"
	ck_slots_sound.tooltip_text = "Slot machine sounds (reels, wins, jackpots). Off keeps the widget but plays it silently."
	ck_slots_sound.set_pressed_no_signal(RS.settings.slots_sound_enabled)
	ck_slots_sound.toggled.connect(_on_ck_slots_sound_toggled)
	sl_slots_volume = HSlider.new()
	sl_slots_volume.name = &"sl_slots_volume"
	sl_slots_volume.min_value = 0
	sl_slots_volume.max_value = 100
	sl_slots_volume.step = 1
	# The mouse wheel scrolls the window, never changes the volume by accident.
	sl_slots_volume.scrollable = false
	sl_slots_volume.custom_minimum_size.x = 80.0
	sl_slots_volume.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sl_slots_volume.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sl_slots_volume.tooltip_text = "Volume of the slot machine sounds only. \"Effects volume\" on the Start tab scales them too."
	sl_slots_volume.set_value_no_signal(pct)
	sl_slots_volume.value_changed.connect(_on_sl_slots_volume_changed)
	lb_slots_volume_value = Label.new()
	lb_slots_volume_value.name = &"lb_slots_volume_value"
	lb_slots_volume_value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lb_slots_volume_value.text = effects_volume_text(pct)
	for n: Control in [ck_slots_sound, sl_slots_volume, lb_slots_volume_value]:
		hb_slots.add_child(n)
	# Fixed width (fits "100%"), measured in the window's theme.
	var font: Font = lb_slots_volume_value.get_theme_font(&"font")
	var font_size: int = lb_slots_volume_value.get_theme_font_size(&"font_size")
	lb_slots_volume_value.custom_minimum_size.x = ceili(font.get_string_size(effects_volume_text(100),
		HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x) + 2


func _on_ck_slots_sound_toggled(toggled_on: bool) -> void:
	RS.settings.slots_sound_enabled = toggled_on
	if RS.slots:
		RS.slots.apply_sound_settings()
	RS.mark_settings_dirty()


func _on_sl_slots_volume_changed(value: float) -> void:
	var pct: int = RSSfx.clamp_percent(roundi(value))
	RS.settings.slots_volume_percent = pct
	lb_slots_volume_value.text = effects_volume_text(pct)
	if RS.slots:
		RS.slots.apply_sound_settings()
	RS.mark_settings_dirty()


## Roulette wheel widget for nivek "roulette" spins
## (RSSettings.roulette_widget_enabled). Off hides a running wheel at once.
func _on_ck_roulette_widget_toggled(toggled_on: bool) -> void:
	RS.settings.roulette_widget_enabled = toggled_on
	if RS.roulette:
		RS.roulette.apply_settings()
	RS.mark_settings_dirty()


## Kevin's channel-specific triggers (see RSSettings.kevin_channel_extras).
func _on_ck_kevin_channel_extras_toggled(toggled_on: bool) -> void:
	RS.settings.kevin_channel_extras = toggled_on
	RS.mark_settings_dirty()
	# Kevin's channel-specific chat commands join or leave !help without a
	# reconnect (a no-op before the Twitch connection listed the commands).
	if is_instance_valid(RS.custom):
		RS.custom.sync_kevin_commands()


func _on_btn_debug_pressed() -> void:
	RS.debug_view.visible = !RS.debug_view.visible
#endregion


#region Diagnostics
# Advanced tab, below Toggle Debug View, built in code before fit_to_content()
# measures the window (start()), so the window is created at its final size:
# - "Diagnostics" caption (RSConfigHeader).
# - "Share diagnostics" toggle (RSSettings.share_diagnostics_enabled, default
#   off): the explicit opt-in consent. Writes RS.settings at once and marks it
#   dirty (debounced save), like the other toggles.
# - One muted, autowrapped sentence saying what is sent (DIAGNOSTICS_NOTE).
# - "Send diagnostics" + a status label on one row. The button is disabled
#   while the toggle is off and the label then reads RSDiagnostics.STATUS_OFF;
#   send_diagnostics() also refuses on its own while off (nothing is sent).
#   While on but with no device token configured (env, nivek_relay.env or the
#   Start tab's field, RSDiagnostics.has_device_token), the button is disabled
#   too and the label reads RSDiagnostics.STATUS_NO_TOKEN (the endpoint needs
#   the token; send_report refuses on its own as well). Otherwise it sends one
#   "manual" report (RSDiagnostics.send_report), from config mode too. The
#   status ("Sending...", "Sent", "Failed: ...") shows in the label, which clips
#   its text (full text in its tooltip) and sits next to the taller button, so
#   a new status never changes the window's or the row's size.
# The startup report (toggle on, once after Start) is RSMain._start_sources.
const DIAGNOSTICS_TITLE := "Diagnostics"
const DIAGNOSTICS_TOGGLE_TEXT := "Share diagnostics"
const DIAGNOSTICS_NOTE := "Sends sanitized error logs (no channel names, usernames, tokens or passwords) to help fix problems."
const DIAGNOSTICS_SEND_TEXT := "Send diagnostics"
var lb_diagnostics_header: Label
var ck_share_diagnostics: CheckButton
var lb_diagnostics_note: Label
var hb_diagnostics: HBoxContainer
var btn_send_diagnostics: Button
var lb_diagnostics_status: Label


func _build_diagnostics_controls() -> void:
	if ck_share_diagnostics != null:
		return
	lb_diagnostics_header = _interactions_header(&"lb_diagnostics_header", DIAGNOSTICS_TITLE)

	ck_share_diagnostics = CheckButton.new()
	ck_share_diagnostics.name = &"ck_share_diagnostics"
	ck_share_diagnostics.text = DIAGNOSTICS_TOGGLE_TEXT
	ck_share_diagnostics.tooltip_text = "Off: nothing is ever sent. On: sanitized log files are sent once after Save & Start Overlay, and when you press Send diagnostics. Never settings, sounds or videos."
	ck_share_diagnostics.set_pressed_no_signal(RS.settings.share_diagnostics_enabled)
	ck_share_diagnostics.toggled.connect(_on_ck_share_diagnostics_toggled)

	lb_diagnostics_note = Label.new()
	lb_diagnostics_note.name = &"lb_diagnostics_note"
	lb_diagnostics_note.text = DIAGNOSTICS_NOTE
	lb_diagnostics_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lb_diagnostics_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lb_diagnostics_note.theme_type_variation = &"RSConfigMuted"

	hb_diagnostics = HBoxContainer.new()
	hb_diagnostics.name = &"hb_diagnostics"
	hb_diagnostics.add_theme_constant_override(&"separation", 8)
	btn_send_diagnostics = Button.new()
	btn_send_diagnostics.name = &"btn_send_diagnostics"
	btn_send_diagnostics.text = DIAGNOSTICS_SEND_TEXT
	btn_send_diagnostics.tooltip_text = "Sends one sanitized log report now (needs Share diagnostics on and a device token)."
	btn_send_diagnostics.pressed.connect(send_diagnostics)
	lb_diagnostics_status = Label.new()
	lb_diagnostics_status.name = &"lb_diagnostics_status"
	lb_diagnostics_status.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lb_diagnostics_status.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lb_diagnostics_status.clip_text = true
	lb_diagnostics_status.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lb_diagnostics_status.theme_type_variation = &"RSConfigMuted"
	# Hover shows the full status when it is clipped.
	lb_diagnostics_status.mouse_filter = Control.MOUSE_FILTER_PASS
	hb_diagnostics.add_child(btn_send_diagnostics)
	hb_diagnostics.add_child(lb_diagnostics_status)

	for n: Control in [lb_diagnostics_header, ck_share_diagnostics, lb_diagnostics_note, hb_diagnostics]:
		vb_advanced.add_child(n)
	if RS.diagnostics != null:
		RS.diagnostics.report_finished.connect(_on_diagnostics_report_finished)
	refresh_diagnostics_controls()


## Toggle and button from RS.settings; the status label shows STATUS_OFF while
## the toggle is off (that wins), STATUS_NO_TOKEN while on without a device
## token, else the last report's status. The button is enabled only while on,
## paired and not sending.
func refresh_diagnostics_controls() -> void:
	if ck_share_diagnostics == null:
		return
	var on: bool = RS.settings.share_diagnostics_enabled
	ck_share_diagnostics.set_pressed_no_signal(on)
	var busy: bool = RS.diagnostics != null and RS.diagnostics.is_busy()
	var paired: bool = RS.diagnostics != null and RS.diagnostics.has_device_token()
	btn_send_diagnostics.disabled = not on or not paired or busy
	if not on:
		_set_diagnostics_status(RSDiagnostics.STATUS_OFF)
	elif not paired and not busy:
		_set_diagnostics_status(RSDiagnostics.STATUS_NO_TOKEN)
	elif lb_diagnostics_status.text == RSDiagnostics.STATUS_OFF or lb_diagnostics_status.text == RSDiagnostics.STATUS_NO_TOKEN:
		_set_diagnostics_status("")


## The status label's text (clipped in place, never resizes) and its tooltip.
func _set_diagnostics_status(text: String) -> void:
	lb_diagnostics_status.text = text
	lb_diagnostics_status.tooltip_text = text


func _on_ck_share_diagnostics_toggled(toggled_on: bool) -> void:
	RS.settings.share_diagnostics_enabled = toggled_on
	RS.mark_settings_dirty()
	refresh_diagnostics_controls()


## "Send diagnostics": one manual report, only while Share diagnostics is on
## and a device token is configured (otherwise nothing is collected or sent
## and the status says so; RSDiagnostics.send_report checks both itself). True
## when a request was started.
func send_diagnostics() -> bool:
	if not RS.settings.share_diagnostics_enabled or RS.diagnostics == null:
		_set_diagnostics_status(RSDiagnostics.STATUS_OFF)
		refresh_diagnostics_controls()
		return false
	var started: bool = RS.diagnostics.send_report(RSDiagnostics.TRIGGER_MANUAL)
	if started:
		_set_diagnostics_status(RSDiagnostics.STATUS_SENDING)
	refresh_diagnostics_controls()
	return started


func _on_diagnostics_report_finished(_ok: bool, status: String) -> void:
	if lb_diagnostics_status == null:
		return
	_set_diagnostics_status(status)
	refresh_diagnostics_controls()
#endregion


#region Settings warning
# Built in code. Shown at the top of the window only when RSLoader blocked
# settings saves at boot (settings.tres or settings.ini could not be read, see
# RSMain.load_settings), so the user knows their file was kept and why their
# saved values are missing.
# With no warning the label is hidden AND kept out of the content container
# (not a child of vb), so it can never reserve layout space: no empty band
# above the tabs. It goes into the outer vb (pnl_config/scr/mrg/vb), at the
# top above the tabs so it shows on every tab, only when there is a warning to
# show (refresh_settings_warning). It is built in start(), before
# fit_to_content() measures the window, so it never changes the shown size.
var lb_settings_warning: Label


func _build_settings_warning() -> void:
	if lb_settings_warning != null:
		return
	lb_settings_warning = Label.new()
	lb_settings_warning.name = &"lb_settings_warning"
	lb_settings_warning.visible = false
	lb_settings_warning.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lb_settings_warning.add_theme_color_override(&"font_color", Color(1.0, 0.55, 0.35))
	refresh_settings_warning()


func _exit_tree() -> void:
	# Not in the tree while there is no warning: free it with the window.
	if lb_settings_warning != null and not lb_settings_warning.is_inside_tree():
		lb_settings_warning.free()
		lb_settings_warning = null


func refresh_settings_warning() -> void:
	if lb_settings_warning == null:
		return
	var vb := tabs.get_parent() as Container
	# Hidden and out of vb first: if anything below fails, the label stays out
	# of the layout instead of being left visible and empty (an empty Label
	# still takes one line plus the vb separation, ~32 px).
	lb_settings_warning.hide()
	if lb_settings_warning.get_parent() == vb:
		vb.remove_child(lb_settings_warning)
	var text: String = ""
	var loader: RSLoader = RS.loader
	if loader != null and loader.is_settings_save_blocked():
		if loader.settings_quarantined:
			var backup: String = loader.settings_backup_path
			text = "Your settings file %s. It was not changed, and nothing will be saved until you restart.\nFile: %s\n%s\nFix or restore the file (or delete it to start fresh), then restart the overlay." % [
				"is incomplete (cut off)" if loader.settings_cut_off else "could not be read",
				RSSettings.get_settings_filepath(),
				("Backup copy: %s" % backup) if not backup.is_empty() else "A backup copy could not be written.",
			]
		elif loader.settings_recovery_backup_failed:
			text = "Your settings were recovered from %s because %s %s, but no backup copy of it could be written, so it was not changed and nothing will be saved until you restart.\nMake sure its folder is writable, then restart the overlay." % [
				loader.last_loaded_path,
				RSSettings.get_settings_filepath(),
				"is incomplete (cut off)" if loader.last_load_cut_off else "could not be used",
			]
		elif loader.settings_migration_backup_failed:
			text = "Your settings were loaded, but no backup copy of the file could be written before updating it to this version, so it was not changed and nothing will be saved until you restart.\nFile: %s\nMake sure its folder is writable, then restart the overlay." % loader.last_loaded_path
		else:
			text = "Your settings could not be loaded (%s). Your files were not changed, and nothing will be saved until you restart. Fix the file, then restart the overlay." % loader.settings_save_block_reason
	lb_settings_warning.text = text
	# Only a non-empty warning enters vb (at the top) and is shown.
	if text.strip_edges().is_empty():
		return
	vb.add_child(lb_settings_warning)
	vb.move_child(lb_settings_warning, 0)
	lb_settings_warning.show()
#endregion


#region Viewer thanks (RSThanks)
# Built in code (not in win_config.tscn), on the Widgets & Banners tab right
# below the slots / roulette toggles (and their separator). Each handler sets
# its RSSettings field and calls RS.mark_settings_dirty(). Every row's minimum
# width must stay well under the tab's content width (about 400 px is the
# budget the smoke checks hold rows to), or the window would have to be wider
# (fit_to_content widens it before it is shown rather than clip a row). Hence
# short texts and at most one setting per row, except the first: the banner's
# toggle shares its row with its two sub-toggles (Slots, Rewards), so they add no
# height to the tab.
var ck_thanks: CheckButton
var ck_thanks_slots: CheckButton
var ck_thanks_redemptions: CheckButton
var opt_thanks_position: OptionButton
var sp_thanks_duration: SpinBox
var sp_thanks_min_bits: SpinBox
var btn_thanks_preview: Button
## The window's fixed height, set by fit_to_content() before the window is
## first shown (0 until then): CONFIG_WINDOW_HEIGHT, or the height the tallest
## tab needs with every drawer collapsed if that is more. The fit to the screen
## may still make the window smaller than this (the tabs then scroll).
var natural_height: int = 0


func _build_thanks_controls() -> void:
	if ck_thanks != null:
		return
	var vb: Container = vb_widgets
	var at: int = vb.get_child_count()

	ck_thanks = CheckButton.new()
	ck_thanks.name = &"ck_thanks"
	ck_thanks.text = "Viewer thanks banner"
	ck_thanks.tooltip_text = "Thanks banner naming the viewer. Slots and Rewards also need this on."
	ck_thanks.set_pressed_no_signal(RS.settings.thanks_enabled)
	ck_thanks.toggled.connect(_on_ck_thanks_toggled)
	ck_thanks.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ck_thanks_slots = CheckButton.new()
	ck_thanks_slots.name = &"ck_thanks_slots"
	ck_thanks_slots.text = "Slots"
	ck_thanks_slots.tooltip_text = "Also thank viewers for slot machine spins. Quick repeats by the same viewer are skipped."
	ck_thanks_slots.set_pressed_no_signal(RS.settings.thanks_slots_enabled)
	ck_thanks_slots.toggled.connect(_on_ck_thanks_slots_toggled)
	ck_thanks_redemptions = CheckButton.new()
	ck_thanks_redemptions.name = &"ck_thanks_redemptions"
	ck_thanks_redemptions.text = "Rewards"
	ck_thanks_redemptions.tooltip_text = "Also thank viewers for channel-point rewards that do something on the overlay. Quick repeats of a reward by the same viewer are skipped."
	ck_thanks_redemptions.set_pressed_no_signal(RS.settings.thanks_redemptions_enabled)
	ck_thanks_redemptions.toggled.connect(_on_ck_thanks_redemptions_toggled)
	var row_toggles := HBoxContainer.new()
	row_toggles.name = &"hb_thanks_toggles"
	for ck: CheckButton in [ck_thanks, ck_thanks_slots, ck_thanks_redemptions]:
		row_toggles.add_child(ck)

	var row_pos := HBoxContainer.new()
	row_pos.name = &"hb_thanks_position"
	opt_thanks_position = OptionButton.new()
	opt_thanks_position.name = &"opt_thanks_position"
	opt_thanks_position.add_item("Bottom center")
	opt_thanks_position.add_item("Lower right")
	opt_thanks_position.select(maxi(RSThanks.PRESETS.find(RSThanks.preset_or_default(RS.settings.thanks_position)), 0))
	opt_thanks_position.item_selected.connect(_on_opt_thanks_position_selected)
	btn_thanks_preview = Button.new()
	btn_thanks_preview.name = &"btn_thanks_preview"
	btn_thanks_preview.text = "Preview"
	btn_thanks_preview.pressed.connect(_on_btn_thanks_preview_pressed)
	# The overlay draws nothing until it is started ("Save & Start Overlay",
	# RSMain startup rule), so Preview is only offered from then on.
	_refresh_thanks_preview()
	if not RS.overlay_activated.is_connected(_refresh_thanks_preview):
		RS.overlay_activated.connect(_refresh_thanks_preview)
	row_pos.add_child(_thanks_caption("Position"))
	row_pos.add_child(opt_thanks_position)
	row_pos.add_child(btn_thanks_preview)

	var row_dur := HBoxContainer.new()
	row_dur.name = &"hb_thanks_duration"
	sp_thanks_duration = SpinBox.new()
	sp_thanks_duration.name = &"sp_thanks_duration"
	sp_thanks_duration.min_value = RSThanks.DURATION_MIN_S
	sp_thanks_duration.max_value = RSThanks.DURATION_MAX_S
	sp_thanks_duration.step = 0.5
	sp_thanks_duration.suffix = "s"
	sp_thanks_duration.set_value_no_signal(clampf(RS.settings.thanks_duration_s, RSThanks.DURATION_MIN_S, RSThanks.DURATION_MAX_S))
	sp_thanks_duration.value_changed.connect(_on_sp_thanks_duration_changed)
	row_dur.add_child(_thanks_caption("Duration"))
	row_dur.add_child(sp_thanks_duration)

	var row_bits := HBoxContainer.new()
	row_bits.name = &"hb_thanks_min_bits"
	sp_thanks_min_bits = SpinBox.new()
	sp_thanks_min_bits.name = &"sp_thanks_min_bits"
	sp_thanks_min_bits.min_value = 0
	sp_thanks_min_bits.max_value = 1000000
	sp_thanks_min_bits.step = 1
	sp_thanks_min_bits.set_value_no_signal(maxi(RS.settings.thanks_min_bits, 0))
	sp_thanks_min_bits.value_changed.connect(_on_sp_thanks_min_bits_changed)
	row_bits.add_child(_thanks_caption("Min Bits for cheers"))
	row_bits.add_child(sp_thanks_min_bits)

	for n: Control in [row_toggles, row_pos, row_dur, row_bits]:
		vb.add_child(n)
		vb.move_child(n, at)
		at += 1


## Height the window needs to show the tallest tab (as its rows are now: open
## drawers count) without scrolling, plus the pinned primary button: the outer
## margin container's minimum height, with the tab pages' minimum height (which
## doesn't depend on their content, see the Tabs region) replaced by the
## tallest page's content, plus the panel and scroll container padding.
## Autowrapped labels report their real height only at their final width (after
## a layout pass, or after fit_to_content() gave them that width).
func content_height() -> int:
	return ceili(content_height_f())


## content_height() before rounding up to whole pixels (minimum sizes can be
## fractional, e.g. a label's font line height).
func content_height_f() -> float:
	var pnl := scr_config.get_parent() as PanelContainer
	var mrg := get_node(^"pnl_config/scr/mrg") as Control
	var h: float = mrg.get_combined_minimum_size().y + tab_pages_extra_height()
	if pnl.has_theme_stylebox(&"panel"):
		h += pnl.get_theme_stylebox(&"panel").get_minimum_size().y
	if scr_config.has_theme_stylebox(&"panel"):
		h += scr_config.get_theme_stylebox(&"panel").get_minimum_size().y
	return h


## Height a tab page needs to show all its rows without scrolling: its content's
## minimum height plus the page's own padding.
func tab_page_needed_height(i: int) -> float:
	var page := tabs.get_tab_control(i) as ScrollContainer
	var content := tab_content(i)
	if page == null or content == null:
		return 0.0
	var h: float = content.get_combined_minimum_size().y
	if page.has_theme_stylebox(&"panel"):
		h += page.get_theme_stylebox(&"panel").get_minimum_size().y
	return h


## Index of the tab that needs the most height (as its rows are now).
func tallest_tab() -> int:
	var best: int = 0
	var best_h: float = -1.0
	for i: int in tabs.get_tab_count():
		var h: float = tab_page_needed_height(i)
		if h > best_h:
			best_h = h
			best = i
	return best


## How much more height than the TabContainer's own minimum the tallest page
## needs to show all its rows (0 when every page fits in that minimum).
func tab_pages_extra_height() -> float:
	var need: float = 0.0
	var page_min: float = 0.0
	for i: int in tabs.get_tab_count():
		need = maxf(need, tab_page_needed_height(i))
		var page := tabs.get_tab_control(i)
		if page != null:
			page_min = maxf(page_min, page.get_combined_minimum_size().y)
	return maxf(need - page_min, 0.0)


## Minimum width of the scrolled content (the margin container: the tab bar with
## every tab title uncut, the widest page and the primary button).
func content_min_width() -> float:
	return (get_node(^"pnl_config/scr/mrg") as Control).get_combined_minimum_size().x


## Width the scroll container shows without scrolling sideways: the window width
## minus the panel and scroll container padding and the vertical scrollbar when
## that is visible. Derived from the window size, so it holds before layout and
## while the window is hidden.
func scroll_viewport_width() -> float:
	var w: float = size.x
	var pnl := scr_config.get_parent() as PanelContainer
	if pnl.has_theme_stylebox(&"panel"):
		w -= pnl.get_theme_stylebox(&"panel").get_minimum_size().x
	if scr_config.has_theme_stylebox(&"panel"):
		w -= scr_config.get_theme_stylebox(&"panel").get_minimum_size().x
	var vbar := scr_config.get_v_scroll_bar()
	if vbar != null and vbar.visible:
		w -= vbar.get_combined_minimum_size().x
	return w


## Gives the window its one and only size, then RSUtl.fit_and_center_window_to_display
## shrinks it to the usable area on a small display (the tabs scroll the rest)
## and centers it. RSMain.start_everything calls it after start() and BEFORE the
## window is first shown, so the native window is created at this size (see
## _init) and never resized after.
## - Width: the scene's width, or wider if the tab bar (every title uncut) or a
##   row needs it (display or font scaling), so nothing is cut or scrolls.
## - Height: CONFIG_WINDOW_HEIGHT, or more if the tallest tab with every drawer
##   collapsed needs it (natural_height). The same for every tab. Locked once
##   fitted (lock_height): the user can drag the width, not the height.
## - Tab bar: every title uncut with TAB_GAP around and between the tabs (with
##   the bundled Rubik 20 px font that makes the window about 728 px wide).
## It works on the hidden window: containers don't lay out hidden children, but
## minimum sizes don't need a layout pass, except for the autowrapped labels,
## which are given here the width they get once shown.
func fit_to_content() -> void:
	var pnl := scr_config.get_parent() as PanelContainer
	var mrg := get_node(^"pnl_config/scr/mrg") as MarginContainer
	# The scene's limits while fitting (a second call must not keep an old lock).
	unlock_height()
	# Measure the tab bar with the smallest gaps: the window is made at least
	# wide enough for every title uncut with TAB_GAP around and between them.
	_apply_tab_gaps(TAB_GAP, TAB_GAP, TAB_GAP)
	var chrome_w: float = 0.0
	if pnl.has_theme_stylebox(&"panel"):
		chrome_w += pnl.get_theme_stylebox(&"panel").get_minimum_size().x
	if scr_config.has_theme_stylebox(&"panel"):
		chrome_w += scr_config.get_theme_stylebox(&"panel").get_minimum_size().x
	var need_w: int = ceili(content_min_width() + chrome_w)
	if size.x < need_w:
		size.x = need_w
	# Autowrapped labels: in the outer box (the settings warning) at the content
	# width, in the tab pages at the page's content width (no scrollbar: none
	# shows with every drawer collapsed).
	var w: float = size.x - chrome_w - mrg.get_theme_constant(&"margin_left") - mrg.get_theme_constant(&"margin_right")
	_fit_wrap_labels(tabs.get_parent(), w, false)
	var page_w: float = w
	if tabs.has_theme_stylebox(&"panel"):
		page_w -= tabs.get_theme_stylebox(&"panel").get_minimum_size().x
	for i: int in tabs.get_tab_count():
		var page := tabs.get_tab_control(i)
		var content := tab_content(i)
		if page == null or content == null:
			continue
		var cw: float = page_w
		if page.has_theme_stylebox(&"panel"):
			cw -= page.get_theme_stylebox(&"panel").get_minimum_size().x
		_fit_wrap_labels(content, cw, true)
	natural_height = maxi(maxi(content_height(), CONFIG_WINDOW_HEIGHT), min_size.y)
	size.y = natural_height
	RSUtl.fit_and_center_window_to_display(self)
	# Equal tab gaps for the final width (size_changed already did this when
	# the width changed; also when it didn't).
	update_tab_gaps()
	# Fixed height from here on: only the width can be dragged. Still hidden,
	# so this never resizes a shown window.
	lock_height()


## Sets every visible autowrapped Label under `root` (its direct children only
## unless `deep`) to width `w`, so its minimum height is the one it gets once
## shown. Hidden controls (collapsed drawers) are skipped with their children.
func _fit_wrap_labels(root: Node, w: float, deep: bool) -> void:
	for c: Node in root.get_children():
		var ctl := c as Control
		if ctl == null or not ctl.visible:
			continue
		var lb := ctl as Label
		if lb != null and lb.autowrap_mode != TextServer.AUTOWRAP_OFF:
			lb.size = Vector2(w, lb.size.y)
			lb.update_minimum_size()
		elif deep and ctl is Container:
			_fit_wrap_labels(ctl, w, true)


func _thanks_caption(text: String) -> Label:
	var lb := Label.new()
	lb.text = text
	return lb


func _on_ck_thanks_toggled(toggled_on: bool) -> void:
	RS.settings.thanks_enabled = toggled_on
	RS.mark_settings_dirty()


func _on_ck_thanks_slots_toggled(toggled_on: bool) -> void:
	RS.settings.thanks_slots_enabled = toggled_on
	RS.mark_settings_dirty()


func _on_ck_thanks_redemptions_toggled(toggled_on: bool) -> void:
	RS.settings.thanks_redemptions_enabled = toggled_on
	RS.mark_settings_dirty()


## index = position in RSThanks.PRESETS. Moves a banner that is showing.
func _on_opt_thanks_position_selected(index: int) -> void:
	var preset: String = RSThanks.PRESETS[clampi(index, 0, RSThanks.PRESETS.size() - 1)]
	if RS.thanks:
		RS.thanks.set_position_preset(preset)
	else:
		RS.settings.thanks_position = preset
	RS.mark_settings_dirty()


func _on_sp_thanks_duration_changed(value: float) -> void:
	RS.settings.thanks_duration_s = clampf(value, RSThanks.DURATION_MIN_S, RSThanks.DURATION_MAX_S)
	RS.mark_settings_dirty()


func _on_sp_thanks_min_bits_changed(value: float) -> void:
	RS.settings.thanks_min_bits = maxi(int(value), 0)
	RS.mark_settings_dirty()


## Shows a sample banner on the overlay (even when the banner is off). Not
## before the overlay is active (the button is disabled until then).
func _on_btn_thanks_preview_pressed() -> void:
	if RS.thanks and RS.overlay_active:
		RS.thanks.preview()


func _refresh_thanks_preview() -> void:
	if btn_thanks_preview == null:
		return
	btn_thanks_preview.disabled = not RS.overlay_active
	btn_thanks_preview.tooltip_text = "Shows a sample banner on the overlay." if RS.overlay_active \
		else "Available once the overlay is started (Save & Start Overlay)."
#endregion


#region Group goal bar (RSGoalBar)
# Built in code right below the thanks rows (Widgets & Banners tab, after a
# separator), with the same rules (see the Viewer thanks region): one setting
# per row, short texts, each row's minimum width well under ~400 px. Called
# from start() right after _build_thanks_controls(), before fit_to_content()
# measures the height.
var ck_goal_bar: CheckButton
var opt_goal_bar_position: OptionButton


func _build_goal_bar_controls() -> void:
	if ck_goal_bar != null:
		return
	var row_after := sp_thanks_min_bits.get_parent() as Control
	var vb := row_after.get_parent() as Container
	var at: int = row_after.get_index() + 1

	var hs := HSeparator.new()
	hs.name = &"hs_goal_bar"

	ck_goal_bar = CheckButton.new()
	ck_goal_bar.name = &"ck_goal_bar"
	ck_goal_bar.text = "Group goal bar"
	ck_goal_bar.tooltip_text = "Progress bar for the group goal from nivek. Shows only while a goal is running."
	ck_goal_bar.set_pressed_no_signal(RS.settings.goal_bar_enabled)
	ck_goal_bar.toggled.connect(_on_ck_goal_bar_toggled)

	var row_pos := HBoxContainer.new()
	row_pos.name = &"hb_goal_bar_position"
	opt_goal_bar_position = OptionButton.new()
	opt_goal_bar_position.name = &"opt_goal_bar_position"
	opt_goal_bar_position.add_item("Top left")
	opt_goal_bar_position.add_item("Middle left")
	opt_goal_bar_position.select(maxi(RSGoalBar.PRESETS.find(RSGoalBar.preset_or_default(RS.settings.goal_bar_position)), 0))
	opt_goal_bar_position.item_selected.connect(_on_opt_goal_bar_position_selected)
	row_pos.add_child(_thanks_caption("Goal bar position"))
	row_pos.add_child(opt_goal_bar_position)

	for n: Control in [hs, ck_goal_bar, row_pos]:
		vb.add_child(n)
		vb.move_child(n, at)
		at += 1


## Off hides the bar at once; on shows the latest goal if it is still active.
func _on_ck_goal_bar_toggled(toggled_on: bool) -> void:
	RS.settings.goal_bar_enabled = toggled_on
	if RS.goal_bar:
		RS.goal_bar.apply_settings()
	RS.mark_settings_dirty()


## index = position in RSGoalBar.PRESETS. Moves the bar if it is showing.
func _on_opt_goal_bar_position_selected(index: int) -> void:
	var preset: String = RSGoalBar.PRESETS[clampi(index, 0, RSGoalBar.PRESETS.size() - 1)]
	if RS.goal_bar:
		RS.goal_bar.set_position_preset(preset)
	else:
		RS.settings.goal_bar_position = preset
	RS.mark_settings_dirty()
#endregion


#region Goal unlock (RSGoalUnlock)
# Two toggles right below the goal bar rows (Widgets & Banners tab, the last
# rows of that tab), same rules as above. Called from
# start() right after _build_goal_bar_controls(), before fit_to_content().
var ck_goal_unlock_effects: CheckButton
var ck_goal_unlock_thanks: CheckButton


func _build_goal_unlock_controls() -> void:
	if ck_goal_unlock_effects != null:
		return
	var row_after := opt_goal_bar_position.get_parent() as Control
	var vb := row_after.get_parent() as Container
	var at: int = row_after.get_index() + 1

	ck_goal_unlock_effects = CheckButton.new()
	ck_goal_unlock_effects.name = &"ck_goal_unlock_effects"
	ck_goal_unlock_effects.text = "Goal unlock effects"
	ck_goal_unlock_effects.tooltip_text = "When a group goal unlocks: its effect (\"chaos\" = Chaos mode) or a short celebration."
	ck_goal_unlock_effects.set_pressed_no_signal(RS.settings.goal_unlock_effects_enabled)
	ck_goal_unlock_effects.toggled.connect(_on_ck_goal_unlock_effects_toggled)

	ck_goal_unlock_thanks = CheckButton.new()
	ck_goal_unlock_thanks.name = &"ck_goal_unlock_thanks"
	ck_goal_unlock_thanks.text = "Goal unlock thanks"
	ck_goal_unlock_thanks.tooltip_text = "Thanks banner naming the goal's top contributor (needs the viewer thanks banner on)."
	ck_goal_unlock_thanks.set_pressed_no_signal(RS.settings.goal_unlock_thanks_enabled)
	ck_goal_unlock_thanks.toggled.connect(_on_ck_goal_unlock_thanks_toggled)

	for n: Control in [ck_goal_unlock_effects, ck_goal_unlock_thanks]:
		vb.add_child(n)
		vb.move_child(n, at)
		at += 1


## Takes effect on the next unlock (a bundle already playing finishes).
func _on_ck_goal_unlock_effects_toggled(toggled_on: bool) -> void:
	RS.settings.goal_unlock_effects_enabled = toggled_on
	RS.mark_settings_dirty()


func _on_ck_goal_unlock_thanks_toggled(toggled_on: bool) -> void:
	RS.settings.goal_unlock_thanks_enabled = toggled_on
	RS.mark_settings_dirty()
#endregion


#region Effects volume (RSSfx)
# One row at the bottom of the Start tab (below the follow / raid / sub alerts
# toggle), same rules as above (one setting per row, minimum width well under
# ~400 px). Called from start() before fit_to_content() measures the height. The slider scales the Effects bus only (RSSfx.set_effects_volume); the
# Notifications bus (chat and follow / raid / sub alert sounds) stays at full
# volume. Like the toggles: applied at once and saved by the debounced autosave.
# Audible feedback: once a change is finished, a very brief existing sound plays
# once on the Effects bus at the new level (play_effects_volume_preview). A
# mouse drag plays it on release (drag_ended), never while dragging; any other
# change (keyboard arrows / Home / End, held keys too) plays it once
# EFFECTS_VOLUME_PREVIEW_SETTLE_S after the last step. Works the same before
# Start and mid-stream (same window, the audio server runs either way). Adds no
# Control, so the window's size never depends on it. Hiding the window (X, Save
# & Start, Save & Return) cancels a pending keyboard preview
# (_on_visibility_changed_effects_volume), so the settle timer never plays a
# sound after the window has closed; a release preview already playing is left
# to finish.
const EFFECTS_VOLUME_LABEL := "Effects volume"
## Existing ~0.2 s sound already used by effects (no new asset).
const EFFECTS_VOLUME_PREVIEW_SFX := "res://local_res/sfx_can_01.ogg"
## Quiet time after a non-drag change (keyboard) before the one preview plays.
const EFFECTS_VOLUME_PREVIEW_SETTLE_S := 0.35
## Emitted right after the preview sound is started, with the slider percent
## now applied to the Effects bus (tests listen to it).
signal effects_volume_previewed(percent: int)
var sl_effects_volume: HSlider
## The "NN%" readout right of the slider. Fixed minimum width (fits "100%"), so
## a new value never changes the row's size.
var lb_effects_volume_value: Label
## The preview player (Effects bus), a child of this window (not a Control).
var sfx_effects_volume_preview: AudioStreamPlayer
## How many previews have played (tests).
var effects_volume_preview_count: int = 0
## One-shot timer for non-drag changes (EFFECTS_VOLUME_PREVIEW_SETTLE_S).
var _effects_volume_preview_timer: Timer
## A mouse drag on the slider is in progress (drag_started .. drag_ended).
var _effects_volume_dragging := false
## The value changed during the current drag (or right before it: the change a
## click on the track makes, whichever order the engine reports it in).
var _effects_volume_drag_changed := false


func _build_effects_volume_controls() -> void:
	if sl_effects_volume != null:
		return
	var vb: Container = vb_start
	var at: int = vb.get_child_count()
	var pct: int = RSSfx.clamp_percent(RS.settings.effects_volume_percent)

	var row := HBoxContainer.new()
	row.name = &"hb_effects_volume"
	row.tooltip_text = "Volume of the effect sounds (rewards, slots, roulette, beans, jumpscares, Beer Nye, TTS...). Chat and follow / raid / sub alert sounds stay at full volume."
	var caption := _thanks_caption(EFFECTS_VOLUME_LABEL)
	caption.name = &"lb_effects_volume"
	sl_effects_volume = HSlider.new()
	sl_effects_volume.name = &"sl_effects_volume"
	sl_effects_volume.min_value = 0
	sl_effects_volume.max_value = 100
	sl_effects_volume.step = 1
	# The mouse wheel scrolls the window, never changes the volume by accident.
	sl_effects_volume.scrollable = false
	sl_effects_volume.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	sl_effects_volume.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	sl_effects_volume.tooltip_text = row.tooltip_text
	sl_effects_volume.set_value_no_signal(pct)
	sl_effects_volume.value_changed.connect(_on_sl_effects_volume_changed)
	sl_effects_volume.value_changed.connect(_on_sl_effects_volume_value_changed_for_preview)
	sl_effects_volume.drag_started.connect(_on_sl_effects_volume_drag_started)
	sl_effects_volume.drag_ended.connect(_on_sl_effects_volume_drag_ended)
	lb_effects_volume_value = Label.new()
	lb_effects_volume_value.name = &"lb_effects_volume_value"
	lb_effects_volume_value.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	lb_effects_volume_value.text = effects_volume_text(pct)
	row.add_child(caption)
	row.add_child(sl_effects_volume)
	row.add_child(lb_effects_volume_value)
	vb.add_child(row)
	vb.move_child(row, at)
	# Measured in the window's theme (now that the label is in the tree).
	var font: Font = lb_effects_volume_value.get_theme_font(&"font")
	var font_size: int = lb_effects_volume_value.get_theme_font_size(&"font_size")
	lb_effects_volume_value.custom_minimum_size.x = ceili(font.get_string_size(effects_volume_text(100),
		HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x) + 2
	# The preview player and its settle timer: plain Nodes on the window itself,
	# outside the content tree, so they take no space.
	var stream := RSSfx.load_stream(EFFECTS_VOLUME_PREVIEW_SFX)
	if stream == null:
		push_warning("RSWinConfig: Effects volume preview sound missing: %s" % EFFECTS_VOLUME_PREVIEW_SFX)
	sfx_effects_volume_preview = RSSfx.make_player("sfx_effects_volume_preview", stream, 0.0, RSSfx.EFFECTS_BUS)
	add_child(sfx_effects_volume_preview)
	_effects_volume_preview_timer = Timer.new()
	_effects_volume_preview_timer.name = &"tm_effects_volume_preview"
	_effects_volume_preview_timer.one_shot = true
	_effects_volume_preview_timer.wait_time = EFFECTS_VOLUME_PREVIEW_SETTLE_S
	_effects_volume_preview_timer.timeout.connect(play_effects_volume_preview)
	add_child(_effects_volume_preview_timer)
	visibility_changed.connect(_on_visibility_changed_effects_volume)


## The window was hidden (closed, Save & Start, Save & Return): drop a pending
## keyboard preview (and a drag the release of which will never arrive), so the
## settle timer can't fire after the window closed. The volume itself was
## already applied and saved; a preview already playing is left to finish.
func _on_visibility_changed_effects_volume() -> void:
	if visible:
		return
	if _effects_volume_preview_timer != null:
		_effects_volume_preview_timer.stop()
	_effects_volume_dragging = false
	_effects_volume_drag_changed = false


## True while a keyboard preview is waiting for its settle time (tests).
func is_effects_volume_preview_pending() -> bool:
	return _effects_volume_preview_timer != null and not _effects_volume_preview_timer.is_stopped()


static func effects_volume_text(percent: int) -> String:
	return "%d%%" % percent


## Live: the Effects bus follows at once (sounds already playing too).
func _on_sl_effects_volume_changed(value: float) -> void:
	var pct: int = RSSfx.clamp_percent(roundi(value))
	RS.settings.effects_volume_percent = pct
	RSSfx.set_effects_volume(pct)
	lb_effects_volume_value.text = effects_volume_text(pct)
	RS.mark_settings_dirty()


## Decides when the preview plays (the volume itself is applied above): never
## during a drag; otherwise (keyboard) once, after the changes settle.
func _on_sl_effects_volume_value_changed_for_preview(_value: float) -> void:
	if _effects_volume_dragging:
		_effects_volume_drag_changed = true
		return
	_effects_volume_preview_timer.start() # restarts: one preview per burst


func _on_sl_effects_volume_drag_started() -> void:
	_effects_volume_dragging = true
	# A click on the track may set the value just before drag_started: that
	# change belongs to this drag and plays on release, not on the timer.
	_effects_volume_drag_changed = not _effects_volume_preview_timer.is_stopped()
	_effects_volume_preview_timer.stop()


## Mouse release: one preview at the new level if the drag changed anything.
func _on_sl_effects_volume_drag_ended(value_changed: bool) -> void:
	var changed: bool = value_changed or _effects_volume_drag_changed
	_effects_volume_dragging = false
	_effects_volume_drag_changed = false
	_effects_volume_preview_timer.stop()
	if changed:
		play_effects_volume_preview()


## Plays the preview sound once on the Effects bus, after making sure the
## slider's value is what the bus (and RS.settings) now hold. Restarts the
## sound if the previous preview is still playing (never overlaps itself).
func play_effects_volume_preview() -> void:
	if _effects_volume_preview_timer != null:
		_effects_volume_preview_timer.stop()
	if sl_effects_volume == null or sfx_effects_volume_preview == null:
		return
	var pct: int = RSSfx.clamp_percent(roundi(sl_effects_volume.value))
	if RSSfx.effects_volume_percent != pct or RS.settings.effects_volume_percent != pct:
		_on_sl_effects_volume_changed(sl_effects_volume.value)
	if sfx_effects_volume_preview.stream == null:
		return
	sfx_effects_volume_preview.bus = RSSfx.EFFECTS_BUS
	RSSfx.play(sfx_effects_volume_preview)
	effects_volume_preview_count += 1
	effects_volume_previewed.emit(pct)


## Drops a pending keyboard preview and stops the sound (tests, restores).
func cancel_effects_volume_preview() -> void:
	if _effects_volume_preview_timer != null:
		_effects_volume_preview_timer.stop()
	_effects_volume_dragging = false
	_effects_volume_drag_changed = false
	if sfx_effects_volume_preview != null:
		sfx_effects_volume_preview.stop()
#endregion


#region Turn Stream Off (OBS)
# Built in code before fit_to_content() measures the window (start()), so every
# control exists before the window is first shown. Same row rules as above (one
# setting per row, short texts).
# - Interactions tab, top: the Power-up toggle and a one-line note under it
#   (Power-up only; the OBS connection settings are on the Advanced tab).
# - Advanced tab, top: the OBS WebSocket v5 drawer.
# - One opt-in toggle, off by default (RSSettings
#   turn_stream_off_power_up_enabled): the "Turn Stream Off" Power-up (Bits)
#   is the only trigger. Like the other toggles it writes RS.settings at once
#   (debounced save), and connects or disconnects OBS once the overlay runs
#   (NoOBSWS.sync_turn_stream_off_connection).
# - The OBS WebSocket host, port and password (RSSettings obs_websocket_url /
#   _port / _password) sit in a drawer, collapsed by default and again whenever
#   the window is hidden; btn_obs_drawer opens and closes it. Committed like
#   the device token: Enter in a field, or the primary button; X while running
#   drops an unsaved edit. The password field is secret (dots, no reveal).
# Fixed window size: the drawer opens inside its tab's scroll container (the
# page's minimum height doesn't depend on its content, see the Tabs region).
# The window itself has wrap_controls off, so a taller content never resizes
# it: the tab scrolls instead (a vertical scrollbar may appear; the page's
# minimum width already leaves room for it). Nothing here calls a resize (smoke
# checks config_obs_drawer, config_tabs and config_shown_once).
const OBS_DRAWER_CLOSED_TEXT := "+ OBS WebSocket v5 connection"
const OBS_DRAWER_OPEN_TEXT := "- OBS WebSocket v5 connection"
const TURN_STREAM_OFF_NOTE := "Power-up only. OBS WebSocket settings are on the Advanced tab."
var ck_turn_stream_off_power_up: CheckButton
## The note under the Power-up toggle (autowrapped, Interactions tab).
var lb_turn_stream_off_note: Label
var btn_obs_drawer: Button
## The drawer body (hidden = collapsed).
var gc_obs: GridContainer
var ln_obs_host: LineEdit
var ln_obs_port: LineEdit
var ln_obs_password: LineEdit


func _build_turn_stream_off_controls() -> void:
	if ck_turn_stream_off_power_up != null:
		return

	ck_turn_stream_off_power_up = CheckButton.new()
	ck_turn_stream_off_power_up.name = &"ck_turn_stream_off_power_up"
	ck_turn_stream_off_power_up.text = "\"%s\" Power-up" % RSCustom.TURN_STREAM_OFF_POWER_UP
	ck_turn_stream_off_power_up.tooltip_text = "The \"%s\" Power-up (Bits): a %d s countdown with no cancel, then OBS stops the stream. Off: the Power-up does nothing. Needs the OBS WebSocket settings (Advanced tab)." % [
		RSCustom.TURN_STREAM_OFF_POWER_UP, int(RSAlertOverlay.DURATION)]
	ck_turn_stream_off_power_up.set_pressed_no_signal(RS.settings.turn_stream_off_power_up_enabled)
	ck_turn_stream_off_power_up.toggled.connect(_on_ck_turn_stream_off_power_up_toggled)

	lb_turn_stream_off_note = Label.new()
	lb_turn_stream_off_note.name = &"lb_turn_stream_off_note"
	lb_turn_stream_off_note.text = TURN_STREAM_OFF_NOTE
	lb_turn_stream_off_note.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lb_turn_stream_off_note.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	# Muted helper text (config theme variation, #9aa5b8).
	lb_turn_stream_off_note.theme_type_variation = &"RSConfigMuted"

	btn_obs_drawer = Button.new()
	btn_obs_drawer.name = &"btn_obs_drawer"
	btn_obs_drawer.toggle_mode = true
	btn_obs_drawer.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn_obs_drawer.clip_text = true
	btn_obs_drawer.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn_obs_drawer.text = OBS_DRAWER_CLOSED_TEXT
	btn_obs_drawer.tooltip_text = "Shows or hides the OBS WebSocket connection settings (OBS: Tools > WebSocket Server Settings)."
	btn_obs_drawer.toggled.connect(_on_btn_obs_drawer_toggled)

	gc_obs = GridContainer.new()
	gc_obs.name = &"gc_obs"
	gc_obs.columns = 2
	gc_obs.add_theme_constant_override(&"h_separation", 8)
	gc_obs.add_theme_constant_override(&"v_separation", 8)
	gc_obs.visible = false
	_add_drawer_card(gc_obs)
	ln_obs_host = _obs_field(&"ln_obs_host", "localhost", "OBS WebSocket host, e.g. localhost or 127.0.0.1. Enter or the primary button saves it.")
	ln_obs_port = _obs_field(&"ln_obs_port", "4455", "OBS WebSocket port (1-65535). Enter or the primary button saves it.")
	ln_obs_password = _obs_field(&"ln_obs_password", "Server password", "OBS WebSocket server password. Never shown in clear. Enter or the primary button saves it.")
	ln_obs_password.secret = true
	ln_obs_password.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_PASSWORD
	gc_obs.add_child(_thanks_caption("Host"))
	gc_obs.add_child(ln_obs_host)
	gc_obs.add_child(_thanks_caption("Port"))
	gc_obs.add_child(ln_obs_port)
	gc_obs.add_child(_thanks_caption("Password"))
	gc_obs.add_child(ln_obs_password)
	load_obs_fields()

	# The Power-up toggle and its note are placed on the Interactions tab, in its
	# "Power-ups" section, by _build_interactions_controls().
	var at: int = 0
	for n: Control in [btn_obs_drawer, gc_obs]:
		vb_advanced.add_child(n)
		vb_advanced.move_child(n, at)
		at += 1
	# Collapsed again whenever the window is hidden: closed each time it shows.
	visibility_changed.connect(_on_visibility_changed_obs_drawer)
	# Right under it: the OBS scene & source names drawer.
	_build_obs_names_controls(at)


func _obs_field(node_name: StringName, placeholder: String, tooltip: String) -> LineEdit:
	var ln := LineEdit.new()
	ln.name = node_name
	ln.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ln.placeholder_text = placeholder
	ln.tooltip_text = tooltip
	ln.caret_blink = true
	ln.text_submitted.connect(func(_t: String) -> void: apply_obs_fields())
	return ln


## True while the OBS drawer is open.
func is_obs_drawer_open() -> bool:
	return gc_obs != null and gc_obs.visible


## Opens or closes the drawer (same as clicking btn_obs_drawer).
func set_obs_drawer_open(open: bool) -> void:
	if btn_obs_drawer == null:
		return
	if btn_obs_drawer.button_pressed != open:
		btn_obs_drawer.button_pressed = open # emits toggled
	else:
		_on_btn_obs_drawer_toggled(open)


func _on_btn_obs_drawer_toggled(toggled_on: bool) -> void:
	gc_obs.visible = toggled_on
	btn_obs_drawer.text = OBS_DRAWER_OPEN_TEXT if toggled_on else OBS_DRAWER_CLOSED_TEXT


func _on_visibility_changed_obs_drawer() -> void:
	if not visible:
		set_obs_drawer_open(false)


## Fills the OBS fields from RS.settings (port 0 = unset shows the placeholder).
func load_obs_fields() -> void:
	if ln_obs_host == null:
		return
	ln_obs_host.text = RS.settings.obs_websocket_url
	ln_obs_port.text = str(RS.settings.obs_websocket_port) if RS.settings.obs_websocket_port > 0 else ""
	ln_obs_password.text = RS.settings.obs_websocket_password


## Enter in an OBS field: saves the three fields now and, once the overlay
## runs, reconnects OBS with them (only while the Turn Stream Off toggle is on).
func apply_obs_fields() -> void:
	var changed: bool = _take_obs_fields()
	RS.save_settings()
	if changed and RS.overlay_active:
		RS.no_obs_ws.sync_turn_stream_off_connection(true)


## Copies the OBS fields into RS.settings (no save). The host is trimmed; a
## port that is not 1-65535 keeps the saved one (the field shows it again);
## blank port = unset (0). True when a setting changed.
func _take_obs_fields() -> bool:
	if ln_obs_host == null:
		return false
	var s: RSSettings = RS.settings
	var changed := false
	var host: String = ln_obs_host.text.strip_edges()
	if ln_obs_host.text != host:
		ln_obs_host.text = host
	if host != s.obs_websocket_url:
		s.obs_websocket_url = host
		changed = true
	var port_text: String = ln_obs_port.text.strip_edges()
	var port: int = s.obs_websocket_port
	if port_text.is_empty():
		port = 0
	elif port_text.is_valid_int() and int(port_text) >= 1 and int(port_text) <= 65535:
		port = int(port_text)
	ln_obs_port.text = str(port) if port > 0 else ""
	if port != s.obs_websocket_port:
		s.obs_websocket_port = port
		changed = true
	if ln_obs_password.text != s.obs_websocket_password:
		s.obs_websocket_password = ln_obs_password.text
		changed = true
	return changed


func _on_ck_turn_stream_off_power_up_toggled(toggled_on: bool) -> void:
	RS.settings.turn_stream_off_power_up_enabled = toggled_on
	RS.mark_settings_dirty()
	RS.no_obs_ws.sync_turn_stream_off_connection()
#endregion


#region OBS scene & source names
# Advanced tab, right under the OBS WebSocket v5 drawer: a second drawer with
# one field per OBS scene / source / filter name used by Kevin's
# channel-specific OBS actions (RSSettings.OBS_NAME_DEFAULTS; those actions
# stay behind kevin_channel_extras). Same rules as the OBS WebSocket drawer:
# built before fit_to_content(), collapsed by default and again whenever the
# window is hidden, opens inside its tab's scroll container (never resizes the
# window), committed by Enter in a field or the primary button, X while running
# drops an unsaved edit. A blank field means the default name (the field shows
# it again). Names are read when an action runs, so nothing reconnects (smoke
# check config_obs_names_drawer).
const OBS_NAMES_DRAWER_CLOSED_TEXT := "+ OBS scene & source names"
const OBS_NAMES_DRAWER_OPEN_TEXT := "- OBS scene & source names"
## [RSSettings property, caption, tooltip], in drawer order.
const OBS_NAME_FIELDS: Array = [
	[&"obs_overlay_scene", "Overlay scene", "Scene holding the mute icon and the BRB text."],
	[&"obs_mute_icon_source", "Mute icon", "Source in the overlay scene shown while the mic is muted."],
	[&"obs_brb_source", "BRB text", "Source in the overlay scene toggled by the cig break reward and button."],
	[&"obs_mic_input", "Mic input", "Audio input muted by \"Toggle mute mic on stream\" and the mic button."],
	[&"obs_browser_input", "Browser input", "Audio input muted by the floating-menu Brave button."],
	[&"obs_music_input", "Music input", "Audio input muted by !toggle_music."],
	[&"obs_pixelate_source", "Pixelate source", "Source whose pixelate filter the floating-menu button toggles."],
	[&"obs_pixelate_filter", "Pixelate filter", "Filter on the pixelate source."],
	[&"obs_cam_cutout_source", "Cam cutout", "Source whose colour filter \"Change streamer colour\" tints."],
	[&"obs_cam_composite_source", "Cam composite", "Source whose colour filter \"Change streamer colour\" sets the opacity of."],
	[&"obs_colour_filter", "Colour filter", "Colour correction filter on both cam sources."],
	[&"obs_do_it_media", "Do it! media", "Media sources \"Do it!\" restarts (one at random), comma-separated; write \\, for a comma inside a name."],
	[&"obs_panda_no_media", "Pandano media", "Media source !pandano restarts."],
]
var btn_obs_names_drawer: Button
## The drawer body (hidden = collapsed).
var gc_obs_names: GridContainer
## RSSettings property -> its LineEdit.
var obs_name_edits: Dictionary = {}


func _build_obs_names_controls(at: int) -> void:
	if btn_obs_names_drawer != null:
		return
	btn_obs_names_drawer = Button.new()
	btn_obs_names_drawer.name = &"btn_obs_names_drawer"
	btn_obs_names_drawer.toggle_mode = true
	btn_obs_names_drawer.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn_obs_names_drawer.clip_text = true
	btn_obs_names_drawer.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn_obs_names_drawer.text = OBS_NAMES_DRAWER_CLOSED_TEXT
	btn_obs_names_drawer.tooltip_text = "Shows or hides the OBS scene, source and filter names used by the Kevin channel extras OBS actions. Blank = default name."
	btn_obs_names_drawer.toggled.connect(_on_btn_obs_names_drawer_toggled)

	gc_obs_names = GridContainer.new()
	gc_obs_names.name = &"gc_obs_names"
	gc_obs_names.columns = 2
	gc_obs_names.add_theme_constant_override(&"h_separation", 8)
	gc_obs_names.add_theme_constant_override(&"v_separation", 8)
	gc_obs_names.visible = false
	_add_drawer_card(gc_obs_names)
	for f: Array in OBS_NAME_FIELDS:
		var key: StringName = f[0]
		var ln := LineEdit.new()
		ln.name = StringName("ln_" + String(key))
		ln.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		ln.placeholder_text = str(RSSettings.OBS_NAME_DEFAULTS[key])
		ln.tooltip_text = "%s Default: %s. Enter or the primary button saves it." % [f[2], RSSettings.OBS_NAME_DEFAULTS[key]]
		ln.caret_blink = true
		ln.text_submitted.connect(func(_t: String) -> void: apply_obs_name_fields())
		obs_name_edits[key] = ln
		gc_obs_names.add_child(_thanks_caption(f[1]))
		gc_obs_names.add_child(ln)
	load_obs_name_fields()

	for n: Control in [btn_obs_names_drawer, gc_obs_names]:
		vb_advanced.add_child(n)
		vb_advanced.move_child(n, at)
		at += 1
	visibility_changed.connect(_on_visibility_changed_obs_names_drawer)


## True while the OBS names drawer is open.
func is_obs_names_drawer_open() -> bool:
	return gc_obs_names != null and gc_obs_names.visible


## Opens or closes the drawer (same as clicking btn_obs_names_drawer).
func set_obs_names_drawer_open(open: bool) -> void:
	if btn_obs_names_drawer == null:
		return
	if btn_obs_names_drawer.button_pressed != open:
		btn_obs_names_drawer.button_pressed = open # emits toggled
	else:
		_on_btn_obs_names_drawer_toggled(open)


func _on_btn_obs_names_drawer_toggled(toggled_on: bool) -> void:
	gc_obs_names.visible = toggled_on
	btn_obs_names_drawer.text = OBS_NAMES_DRAWER_OPEN_TEXT if toggled_on else OBS_NAMES_DRAWER_CLOSED_TEXT


func _on_visibility_changed_obs_names_drawer() -> void:
	if not visible:
		set_obs_names_drawer_open(false)


## Fills the OBS name fields from RS.settings (a blank saved value shows the
## default it stands for).
func load_obs_name_fields() -> void:
	for key: StringName in obs_name_edits:
		(obs_name_edits[key] as LineEdit).text = RS.settings.obs_name(key)


## Enter in an OBS name field: saves the fields now.
func apply_obs_name_fields() -> void:
	_take_obs_name_fields()
	RS.save_settings()


## Copies the OBS name fields into RS.settings (no save). Each is trimmed; a
## blank field stores the default and shows it again. True when one changed.
## A changed mic or browser input name has its mute state read again while OBS
## is connected (NoOBSWS.refresh_input_mute), so the cached state is not the
## previous input's.
func _take_obs_name_fields() -> bool:
	var changed := false
	for key: StringName in obs_name_edits:
		var ln: LineEdit = obs_name_edits[key]
		var v: String = ln.text.strip_edges()
		if v.is_empty():
			v = str(RSSettings.OBS_NAME_DEFAULTS[key])
		if ln.text != v:
			ln.text = v
		if str(RS.settings.get(key)) != v:
			var name_was: String = RS.settings.obs_name(key)
			RS.settings.set(key, v)
			changed = true
			if RS.settings.obs_name(key) != name_was and RS.no_obs_ws != null:
				RS.no_obs_ws.refresh_input_mute(key)
	return changed
#endregion


#region Interactions sections
# Built in code before fit_to_content() measures the window (start()), so the
# window is created at its final size and never resized for them. Three
# sections, each under a caption with the config theme's RSConfigHeader
# variation (win_config_theme.tres):
# - Power-ups (each off by default, none a Kevin extra): the "Turn Stream Off"
#   toggle and its note (_build_turn_stream_off_controls), then "A mullion
#   beanz" (mullion_beanz_power_up_enabled) and "Jumpscare" (jumpscare_enabled:
#   the "jumpscare" Power-up AND the jumpscare_woman Extension SKU) in a
#   two-column grid.
# - Effects (each on by default, so an upgraded install keeps them): Beans
#   (beans reward, beans / test_beans SKUs, !b), Grenades (Granades! reward,
#   grenades SKU), Fart (fart reward, !fart), Cheer (the Cheer! reward), in a
#   two-column grid.
# - Channel Extras: the scene's ck_kevin_channel_extras, moved last.
# The grids keep the tab short enough to fit the window's fixed height with no
# scrolling (smoke config_tabs). Each toggle writes RS.settings at once and
# marks it dirty (debounced save), like the other toggles; the RSCustom
# handlers read the setting when a trigger arrives, so nothing else to sync.
const INTERACTIONS_POWER_UPS_TITLE := "Power-ups"
const INTERACTIONS_EFFECTS_TITLE := "Effects"
const INTERACTIONS_CHANNEL_EXTRAS_TITLE := "Channel Extras"
var lb_interactions_power_ups: Label
var lb_interactions_effects: Label
var lb_interactions_channel_extras: Label
var gc_interactions_power_ups: GridContainer
var gc_interactions_effects: GridContainer
var ck_mullion_beanz_power_up: CheckButton
var ck_jumpscare: CheckButton
var ck_beans_effect: CheckButton
var ck_grenades_effect: CheckButton
var ck_fart_effect: CheckButton
var ck_cheer_effect: CheckButton


func _build_interactions_controls() -> void:
	if lb_interactions_power_ups != null:
		return
	lb_interactions_power_ups = _interactions_header(&"lb_interactions_power_ups", INTERACTIONS_POWER_UPS_TITLE)
	lb_interactions_effects = _interactions_header(&"lb_interactions_effects", INTERACTIONS_EFFECTS_TITLE)
	lb_interactions_channel_extras = _interactions_header(&"lb_interactions_channel_extras", INTERACTIONS_CHANNEL_EXTRAS_TITLE)

	ck_mullion_beanz_power_up = _interactions_toggle(&"ck_mullion_beanz_power_up", "\"%s\"" % RSCustom.MULLION_BEANZ_POWER_UP,
		"The \"%s\" Power-up (Bits): 11 x 69 fake beans. Off: the Power-up does nothing." % RSCustom.MULLION_BEANZ_POWER_UP,
		RSCustom.GATE_MULLION_BEANZ_POWER_UP)
	ck_jumpscare = _interactions_toggle(&"ck_jumpscare", "Jumpscare",
		"The \"%s\" Power-up and the jumpscare_woman Extension Bits product: a scary face and a scream. Off: both do nothing." % RSCustom.JUMPSCARE_POWER_UP,
		RSCustom.GATE_JUMPSCARE)
	ck_beans_effect = _interactions_toggle(&"ck_beans_effect", "Beans",
		"The \"beans\" channel-point reward, the beans / test_beans Extension Bits products and the !b chat command.",
		RSCustom.GATE_BEANS)
	ck_grenades_effect = _interactions_toggle(&"ck_grenades_effect", "Grenades",
		"The \"Granades!\" channel-point reward and the grenades Extension Bits product.",
		RSCustom.GATE_GRENADES)
	ck_fart_effect = _interactions_toggle(&"ck_fart_effect", "Fart",
		"The \"fart\" channel-point reward and the !fart chat command.",
		RSCustom.GATE_FART)
	ck_cheer_effect = _interactions_toggle(&"ck_cheer_effect", "Cheer",
		"The Cheer! channel-point reward (applause and cheerleaders).",
		RSCustom.GATE_CHEER)

	gc_interactions_power_ups = _interactions_grid(&"gc_interactions_power_ups", [ck_mullion_beanz_power_up, ck_jumpscare])
	gc_interactions_effects = _interactions_grid(&"gc_interactions_effects",
		[ck_beans_effect, ck_grenades_effect, ck_fart_effect, ck_cheer_effect])

	var rows: Array[Control] = [lb_interactions_power_ups]
	if ck_turn_stream_off_power_up != null:
		rows.append(ck_turn_stream_off_power_up)
		rows.append(lb_turn_stream_off_note)
	rows.append_array([gc_interactions_power_ups, lb_interactions_effects, gc_interactions_effects,
		lb_interactions_channel_extras, ck_kevin_channel_extras])
	var at: int = 0
	for n: Control in rows:
		if n.get_parent() == null:
			vb_interactions.add_child(n)
		vb_interactions.move_child(n, at)
		at += 1


func _interactions_header(node_name: StringName, text: String) -> Label:
	var lb := Label.new()
	lb.name = node_name
	lb.text = text
	lb.theme_type_variation = &"RSConfigHeader"
	return lb


## A section toggle bound to the RS.settings bool `key`.
func _interactions_toggle(node_name: StringName, text: String, tooltip: String, key: StringName) -> CheckButton:
	var ck := CheckButton.new()
	ck.name = node_name
	ck.text = text
	ck.tooltip_text = tooltip
	ck.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ck.set_pressed_no_signal(RS.settings.get(key) == true)
	ck.toggled.connect(_on_interactions_toggle.bind(key))
	return ck


func _interactions_grid(node_name: StringName, items: Array) -> GridContainer:
	var gc := GridContainer.new()
	gc.name = node_name
	gc.columns = 2
	gc.add_theme_constant_override(&"h_separation", 8)
	gc.add_theme_constant_override(&"v_separation", 8)
	for n: Control in items:
		gc.add_child(n)
	return gc


func _on_interactions_toggle(toggled_on: bool, key: StringName) -> void:
	RS.settings.set(key, toggled_on)
	RS.mark_settings_dirty()


## The section toggles by RS.settings key (smoke test).
func interactions_toggles() -> Dictionary:
	return {
		RSCustom.GATE_MULLION_BEANZ_POWER_UP: ck_mullion_beanz_power_up,
		RSCustom.GATE_JUMPSCARE: ck_jumpscare,
		RSCustom.GATE_BEANS: ck_beans_effect,
		RSCustom.GATE_GRENADES: ck_grenades_effect,
		RSCustom.GATE_FART: ck_fart_effect,
		RSCustom.GATE_CHEER: ck_cheer_effect,
	}
#endregion


#region Twitch app credentials
# The Twitch application's client ID and client secret (RSSettings client_id /
# client_secret, dev.twitch.tv/console), which RSTwitcher.apply_credentials
# hands to Twitcher at every sign-in/connect. Before this drawer they could only
# be entered by editing settings.tres by hand.
# Built in code right above btn_connect_twitch, the first row of the Start tab
# (the row under that button stays hs_twitch: no note or spacer under it),
# before fit_to_content() measures the window (start()). Same drawer as the OBS
# one: collapsed by default and again whenever the window is hidden, it opens
# inside the Start tab's scroll container, so the window is never resized
# (smoke checks config_twitch_credentials_drawer, config_tabs and
# config_shown_once). Its last row, "Channel", is lb_twitch_login (moved here
# from the scene: the channel the overlay connects to, read-only).
# Committed like the other fields: Enter in a field, the primary button ("Save &
# Start Overlay" / "Save & Return"), or "Connect with Twitcher" (the sign-in
# uses what was typed). X while running drops an unsaved edit; X before Start
# quits without saving. Changed credentials take effect at the next sign-in or
# connect; nothing reconnects when they are saved.
# What a field means on save:
# - Text: replaces the saved value (trimmed).
# - Blank: keeps the saved value. A blank field never wipes a credential, so
#   clearing a field by accident (or the secret field, which is always shown
#   blank) loses nothing.
# - "Forget saved": the one way to clear them. It blanks both fields and, on
#   the next save, clears both saved values (anything typed after it is saved
#   instead). Discarded by X / reopening like any unsaved edit.
# The secret field is secret (dots, no copy) and is never filled with the saved
# secret: it stays blank, its placeholder says whether one is saved. Neither
# value is ever logged or printed. The credentials baked into rs_main.tscn are
# never read here.
# When a save changes the client ID (another application, or "Forget saved")
# before Start, the old application's saved sign-in is cleared
# (RSTwitcher.forget_saved_sign_in) and the new credentials are applied in
# memory at once (RSTwitcher.apply_credentials), before any sign-in: a token
# can't be used or refreshed with another application. A secret-only change
# keeps the sign-in.
# While the overlay runs (RS.overlay_active) a client ID change is saved but
# not applied: EventSub and chat stay up on the current sign-in, whose token is
# not wiped, until the next "Reconnect with Twitcher" or restart, which clear
# it and sign in with the new application (RSTwitcher.defer_sign_in_reset; the
# client ID tooltip says so). Changing it back cancels that. The restart marker
# (user://twitch_sign_in_reset.pending) is written or removed only once
# RS.save_settings() has saved the new ID OK (RSTwitcher.sync_sign_in_reset_marker).
# The drawer also shows, read-only, the OAuth redirect URL the sign-in uses
# (RSSettings.TWITCH_REDIRECT_URL_DEFAULT), to register in the Twitch
# application. No other Twitch value needs typing: the broadcaster is read from
# the first sign-in (RSTwitcher.ensure_broadcaster_id).
const TWITCH_CREDENTIALS_DRAWER_CLOSED_TEXT := "+ Twitch app credentials & channel"
const TWITCH_CREDENTIALS_DRAWER_OPEN_TEXT := "- Twitch app credentials & channel"
const TWITCH_CLIENT_ID_PLACEHOLDER := "Client ID from dev.twitch.tv"
const TWITCH_CLIENT_ID_KEPT_PLACEHOLDER := "Blank keeps the saved ID"
const TWITCH_SECRET_PLACEHOLDER := "Client secret from dev.twitch.tv"
const TWITCH_SECRET_SAVED_PLACEHOLDER := "Saved (hidden). Type to replace"
const TWITCH_FORGET_PENDING_PLACEHOLDER := "Cleared on save"
const TWITCH_CLIENT_ID_TOOLTIP := "Your Twitch application's client ID. Blank keeps the saved one. Enter or the primary button saves it.\nWhile the overlay runs, a new ID is saved but chat and events keep the current sign-in until you press \"Reconnect with Twitcher\" or restart; then you sign in again with the new application."
var btn_twitch_credentials_drawer: Button
## The drawer body (hidden = collapsed).
var gc_twitch_credentials: GridContainer
var ln_twitch_client_id: LineEdit
var ln_twitch_client_secret: LineEdit
var btn_twitch_credentials_forget: Button
## Read-only: the OAuth redirect URL to register in the Twitch application.
var ln_twitch_redirect_url: LineEdit
## "Forget saved" was pressed: the next save clears both saved credentials.
var twitch_credentials_forget_pending := false


func _build_twitch_credentials_controls() -> void:
	if btn_twitch_credentials_drawer != null:
		return
	var vb := btn_connect_twitch.get_parent() as Container

	btn_twitch_credentials_drawer = Button.new()
	btn_twitch_credentials_drawer.name = &"btn_twitch_credentials_drawer"
	btn_twitch_credentials_drawer.toggle_mode = true
	btn_twitch_credentials_drawer.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn_twitch_credentials_drawer.clip_text = true
	btn_twitch_credentials_drawer.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn_twitch_credentials_drawer.text = TWITCH_CREDENTIALS_DRAWER_CLOSED_TEXT
	btn_twitch_credentials_drawer.tooltip_text = "Shows or hides your Twitch application's client ID and secret (dev.twitch.tv/console > Applications).\nWhile the overlay runs, a new client ID takes effect at the next \"Reconnect with Twitcher\" or restart; the current sign-in keeps chat and events up until then."
	btn_twitch_credentials_drawer.toggled.connect(_on_btn_twitch_credentials_drawer_toggled)

	gc_twitch_credentials = GridContainer.new()
	gc_twitch_credentials.name = &"gc_twitch_credentials"
	gc_twitch_credentials.columns = 2
	gc_twitch_credentials.add_theme_constant_override(&"h_separation", 8)
	gc_twitch_credentials.add_theme_constant_override(&"v_separation", 8)
	gc_twitch_credentials.visible = false
	_add_drawer_card(gc_twitch_credentials)
	ln_twitch_client_id = _twitch_credential_field(&"ln_twitch_client_id", TWITCH_CLIENT_ID_TOOLTIP)
	ln_twitch_client_secret = _twitch_credential_field(&"ln_twitch_client_secret",
		"Your Twitch application's client secret. Never shown. Blank keeps the saved one. Enter or the primary button saves it.")
	ln_twitch_client_secret.secret = true
	ln_twitch_client_secret.virtual_keyboard_type = LineEdit.KEYBOARD_TYPE_PASSWORD
	btn_twitch_credentials_forget = Button.new()
	btn_twitch_credentials_forget.name = &"btn_twitch_credentials_forget"
	btn_twitch_credentials_forget.text = "Forget saved"
	btn_twitch_credentials_forget.size_flags_horizontal = Control.SIZE_SHRINK_BEGIN
	btn_twitch_credentials_forget.tooltip_text = "Clears the saved client ID and secret when you save (blank fields otherwise keep them)."
	btn_twitch_credentials_forget.pressed.connect(forget_twitch_credentials)
	ln_twitch_redirect_url = LineEdit.new()
	ln_twitch_redirect_url.name = &"ln_twitch_redirect_url"
	ln_twitch_redirect_url.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ln_twitch_redirect_url.editable = false
	ln_twitch_redirect_url.selecting_enabled = true
	ln_twitch_redirect_url.text = twitch_redirect_url()
	ln_twitch_redirect_url.tooltip_text = "Add this exact URL as an OAuth Redirect URL of your Twitch application (dev.twitch.tv/console). Nothing to type here."
	gc_twitch_credentials.add_child(_thanks_caption("Client ID"))
	gc_twitch_credentials.add_child(ln_twitch_client_id)
	gc_twitch_credentials.add_child(_thanks_caption("Secret"))
	gc_twitch_credentials.add_child(ln_twitch_client_secret)
	gc_twitch_credentials.add_child(_thanks_caption("Redirect"))
	gc_twitch_credentials.add_child(ln_twitch_redirect_url)
	var lb_channel := _thanks_caption("Channel")
	lb_channel.name = &"lb_twitch_channel"
	gc_twitch_credentials.add_child(lb_channel)

	var at: int = btn_connect_twitch.get_index()
	for n: Control in [btn_twitch_credentials_drawer, gc_twitch_credentials]:
		vb.add_child(n)
		vb.move_child(n, at)
		at += 1
	# The channel row: the scene's lb_twitch_login, moved in once the grid is
	# inside the window, so reparent() keeps the scene owner (%lb_twitch_login
	# stays valid). It leaves vb, so the drawer button becomes the tab's first row.
	lb_twitch_login.reparent(gc_twitch_credentials, false)
	lb_twitch_login.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	lb_twitch_login.clip_text = true
	lb_twitch_login.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lb_twitch_login.mouse_filter = Control.MOUSE_FILTER_PASS
	gc_twitch_credentials.add_child(Control.new())
	gc_twitch_credentials.add_child(btn_twitch_credentials_forget)
	load_twitch_credential_fields()
	# Collapsed again whenever the window is hidden: closed each time it shows.
	visibility_changed.connect(_on_visibility_changed_twitch_credentials_drawer)


func _twitch_credential_field(node_name: StringName, tooltip: String) -> LineEdit:
	var ln := LineEdit.new()
	ln.name = node_name
	ln.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	ln.tooltip_text = tooltip
	ln.caret_blink = true
	ln.text_submitted.connect(func(_t: String) -> void: apply_twitch_credentials())
	return ln


## True while the Twitch credentials drawer is open.
func is_twitch_credentials_drawer_open() -> bool:
	return gc_twitch_credentials != null and gc_twitch_credentials.visible


## Opens or closes the drawer (same as clicking btn_twitch_credentials_drawer).
func set_twitch_credentials_drawer_open(open: bool) -> void:
	if btn_twitch_credentials_drawer == null:
		return
	if btn_twitch_credentials_drawer.button_pressed != open:
		btn_twitch_credentials_drawer.button_pressed = open # emits toggled
	else:
		_on_btn_twitch_credentials_drawer_toggled(open)


func _on_btn_twitch_credentials_drawer_toggled(toggled_on: bool) -> void:
	gc_twitch_credentials.visible = toggled_on
	btn_twitch_credentials_drawer.text = TWITCH_CREDENTIALS_DRAWER_OPEN_TEXT if toggled_on \
		else TWITCH_CREDENTIALS_DRAWER_CLOSED_TEXT


func _on_visibility_changed_twitch_credentials_drawer() -> void:
	if not visible:
		set_twitch_credentials_drawer_open(false)


## Fills the fields from RS.settings: the saved client ID, the secret field
## blank (never the saved secret), and drops a pending "Forget saved".
func load_twitch_credential_fields() -> void:
	if ln_twitch_client_id == null:
		return
	twitch_credentials_forget_pending = false
	ln_twitch_client_id.text = RS.settings.client_id
	ln_twitch_client_secret.text = ""
	_refresh_twitch_credential_placeholders()
	ln_twitch_redirect_url.text = twitch_redirect_url()


func _refresh_twitch_credential_placeholders() -> void:
	if twitch_credentials_forget_pending:
		ln_twitch_client_id.placeholder_text = TWITCH_FORGET_PENDING_PLACEHOLDER
		ln_twitch_client_secret.placeholder_text = TWITCH_FORGET_PENDING_PLACEHOLDER
		return
	ln_twitch_client_id.placeholder_text = TWITCH_CLIENT_ID_KEPT_PLACEHOLDER \
		if not RS.settings.client_id.is_empty() else TWITCH_CLIENT_ID_PLACEHOLDER
	ln_twitch_client_secret.placeholder_text = TWITCH_SECRET_SAVED_PLACEHOLDER \
		if not RS.settings.client_secret.is_empty() else TWITCH_SECRET_PLACEHOLDER


## The OAuth redirect URL the sign-in uses (shown read-only in the drawer).
func twitch_redirect_url() -> String:
	if is_instance_valid(RS.twitcher):
		return RS.twitcher.oauth_redirect_url()
	return RSSettings.TWITCH_REDIRECT_URL_DEFAULT


## True when a client secret is saved (for the UI; the value is never shown).
func has_saved_twitch_secret() -> bool:
	return not RS.settings.client_secret.is_empty()


## "Forget saved": blanks both fields; the next save clears both saved values.
func forget_twitch_credentials() -> void:
	if ln_twitch_client_id == null:
		return
	twitch_credentials_forget_pending = true
	ln_twitch_client_id.text = ""
	ln_twitch_client_secret.text = ""
	_refresh_twitch_credential_placeholders()


## Enter in a credential field: saves the credentials now. They take effect at
## the next sign-in or connect.
func apply_twitch_credentials() -> void:
	_take_twitch_credentials()
	RS.save_settings()


## Copies the credential fields into RS.settings (no save), by the rules at the
## top of this region: text replaces (trimmed), blank keeps, a pending "Forget
## saved" clears first. Afterwards the ID field shows the saved ID and the
## secret field is blank again. True when a setting changed. Logs no value.
## A changed client ID clears the old application's saved sign-in, and any
## change is applied to Twitcher in memory at once (see the top of this region).
func _take_twitch_credentials() -> bool:
	if ln_twitch_client_id == null:
		return false
	var s: RSSettings = RS.settings
	var id: String = ln_twitch_client_id.text.strip_edges()
	var secret: String = ln_twitch_client_secret.text.strip_edges()
	var new_id: String = s.client_id
	var new_secret: String = s.client_secret
	if twitch_credentials_forget_pending:
		new_id = ""
		new_secret = ""
	if not id.is_empty():
		new_id = id
	if not secret.is_empty():
		new_secret = secret
	var changed: bool = new_id != s.client_id or new_secret != s.client_secret
	var id_changed: bool = new_id != s.client_id
	s.client_id = new_id
	s.client_secret = new_secret
	load_twitch_credential_fields()
	if changed and is_instance_valid(RS.twitcher):
		if RS.overlay_active and (id_changed or RS.twitcher.sign_in_reset_pending):
			# Mid-stream: don't pull the token out from under the running
			# EventSub/chat session. Applied at the next reconnect or restart.
			# Changed back to the live application cancels it; the saved secret
			# is applied at the next sign-in/connect either way.
			RS.twitcher.defer_sign_in_reset()
		else:
			if id_changed:
				RS.twitcher.forget_saved_sign_in()
			RS.twitcher.apply_credentials()
		refresh_twitch_button()
	return changed
#endregion


#region Custom media (M5: the streamer's own sounds and videos)
# Built in code on the Media & Chat tab, below the Discord invite (start(),
# last), before fit_to_content() measures the window, so every control exists
# before the window is first shown. Same drawer as the OBS / Twitch credentials
# ones: collapsed by default and again whenever the window is hidden, it opens
# inside the tab's scroll container, so the window is never resized. Opening it, adding or removing items and every status message
# only change the scrolled content (smoke checks config_custom_media_drawer and
# config_shown_once).
# - The copyright agreement checkbox (RSSettings.custom_media_copyright_agreed,
#   default off; a toggle like the others: written at once, debounced save).
#   Until it is ticked, "Add sound" / "Add video" are disabled and the status
#   line says why; RSCustomMedia refuses imports without it as well.
# - "Add sound" (.wav/.ogg/.mp3) / "Add video" (.ogv) open a FileDialog on the
#   whole file system (ACCESS_FILESYSTEM, the OS dialog when there is one).
#   The picked file is copied into the media folder on this PC (custom_media/
#   in the data folder; RS.custom_media.import_file_async, which saves the
#   settings); nothing is uploaded. The copy runs in the background, so a
#   large video doesn't freeze the window: the status line says "Copying ..."
#   and both Add buttons stay disabled until it is done (also while the store
#   moves old media into the data folder at startup). The optional name field
#   names it (blank = the file name); that name is also the channel-point
#   reward title that plays it.
# - The ffmpeg command for converting other video is shown, selectable.
# - One row per item: its name, Preview (plays it now; videos only once the
#   overlay is started, since the overlay draws nothing before Start) and
#   Remove (stops it, removes it from the list and deletes its copy).
# - lb_custom_media_status: the result of the last add / remove / preview, in
#   green or red (errors include the reason, e.g. the ffmpeg hint for an
#   unsupported file or a failed settings save).
const CustomMediaStore := preload("res://classes/RSCustomMedia.gd")
const CUSTOM_MEDIA_DRAWER_CLOSED_TEXT := "+ Custom sounds & videos"
const CUSTOM_MEDIA_DRAWER_OPEN_TEXT := "- Custom sounds & videos"
const CUSTOM_MEDIA_AGREE_TEXT := "I won't breach copyright"
const CUSTOM_MEDIA_AGREEMENT := "By ticking this, I confirm that every sound and video I add is my own or that I have permission to use it on stream, and that adding it breaches no one's copyright. Added files stay on this PC and are never uploaded."
const CUSTOM_MEDIA_GATE_HINT := "Tick the copyright agreement above to add sounds and videos."
const CUSTOM_MEDIA_MOVING_HINT := "Moving your sounds and videos into the data folder..."
const CUSTOM_MEDIA_BUSY_TOOLTIP := "Wait until the current copy is done."
const CUSTOM_MEDIA_FORMATS_HINT := "Plays .wav, .ogg and .mp3 sounds and .ogv (Ogg Theora) videos. Convert other videos with ffmpeg:"
const CUSTOM_MEDIA_TRIGGER_HINT := "A channel-point reward named exactly like an item plays it."
const CUSTOM_MEDIA_AUDIO_FILTER := "*.wav, *.ogg, *.mp3 ; Sounds (.wav, .ogg, .mp3)"
const CUSTOM_MEDIA_VIDEO_FILTER := "*.ogv ; Ogg Theora videos (.ogv)"
const CUSTOM_MEDIA_OK_COLOR := Color(0.45, 0.88, 0.5)
const CUSTOM_MEDIA_ERROR_COLOR := Color(1.0, 0.47, 0.42)
var hs_custom_media: HSeparator
var btn_custom_media_drawer: Button
## The drawer body (hidden = collapsed).
var vb_custom_media: VBoxContainer
var ck_custom_media_agree: CheckBox
var ln_custom_media_name: LineEdit
var btn_custom_media_add_audio: Button
var btn_custom_media_add_video: Button
var ln_custom_media_ffmpeg: LineEdit
var lb_custom_media_status: Label
## One row per entry (rebuilt by refresh_custom_media_list).
var vb_custom_media_list: VBoxContainer
## Created at the first "Add ..." click (a Window child: no layout effect).
var fd_custom_media: FileDialog
## "audio" or "video": what the open picker adds.
var custom_media_picker_kind: String = ""
## Tests only: when valid, open_custom_media_picker calls it with (kind,
## filters) instead of showing the file dialog.
var custom_media_picker_hook: Callable = Callable()
## File picks dropped because the config window was already closed (smoke).
var custom_media_picks_ignored: int = 0
## The last status: text and whether it was an error (for tests and tooltips).
var custom_media_status_text: String = ""
var custom_media_status_error := false


func _build_custom_media_controls() -> void:
	if btn_custom_media_drawer != null:
		return
	var vb: Container = vb_media
	var at: int = vb.get_child_count()

	hs_custom_media = HSeparator.new()
	hs_custom_media.name = &"hs_custom_media"

	btn_custom_media_drawer = Button.new()
	btn_custom_media_drawer.name = &"btn_custom_media_drawer"
	btn_custom_media_drawer.toggle_mode = true
	btn_custom_media_drawer.alignment = HORIZONTAL_ALIGNMENT_LEFT
	btn_custom_media_drawer.clip_text = true
	btn_custom_media_drawer.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	btn_custom_media_drawer.text = CUSTOM_MEDIA_DRAWER_CLOSED_TEXT
	btn_custom_media_drawer.tooltip_text = "Shows or hides your own sounds and videos. They are copied to this PC's user data folder and never uploaded."
	btn_custom_media_drawer.toggled.connect(_on_btn_custom_media_drawer_toggled)

	vb_custom_media = VBoxContainer.new()
	vb_custom_media.name = &"vb_custom_media"
	vb_custom_media.visible = false
	_add_drawer_card(vb_custom_media)

	ck_custom_media_agree = CheckBox.new()
	ck_custom_media_agree.name = &"ck_custom_media_agree"
	ck_custom_media_agree.text = CUSTOM_MEDIA_AGREE_TEXT
	ck_custom_media_agree.tooltip_text = CUSTOM_MEDIA_AGREEMENT
	ck_custom_media_agree.set_pressed_no_signal(RS.settings.custom_media_copyright_agreed)
	ck_custom_media_agree.toggled.connect(_on_ck_custom_media_agree_toggled)
	var lb_agreement := _custom_media_wrap_label(&"lb_custom_media_agreement", CUSTOM_MEDIA_AGREEMENT)

	ln_custom_media_name = LineEdit.new()
	ln_custom_media_name.name = &"ln_custom_media_name"
	ln_custom_media_name.placeholder_text = "Name / reward title (optional)"
	ln_custom_media_name.tooltip_text = "Name for the next file you add. Blank uses the file name. A channel-point reward with exactly this title plays it."
	ln_custom_media_name.max_length = CustomMediaStore.MAX_NAME_LENGTH
	ln_custom_media_name.caret_blink = true

	var row_add := HBoxContainer.new()
	row_add.name = &"hb_custom_media_add"
	btn_custom_media_add_audio = Button.new()
	btn_custom_media_add_audio.name = &"btn_custom_media_add_audio"
	btn_custom_media_add_audio.text = "Add sound"
	btn_custom_media_add_audio.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_custom_media_add_audio.pressed.connect(func() -> void: open_custom_media_picker(CustomMediaStore.KIND_AUDIO))
	btn_custom_media_add_video = Button.new()
	btn_custom_media_add_video.name = &"btn_custom_media_add_video"
	btn_custom_media_add_video.text = "Add video"
	btn_custom_media_add_video.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	btn_custom_media_add_video.pressed.connect(func() -> void: open_custom_media_picker(CustomMediaStore.KIND_VIDEO))
	row_add.add_child(btn_custom_media_add_audio)
	row_add.add_child(btn_custom_media_add_video)

	lb_custom_media_status = _custom_media_wrap_label(&"lb_custom_media_status", "")

	var lb_formats := _custom_media_wrap_label(&"lb_custom_media_formats", CUSTOM_MEDIA_FORMATS_HINT)
	ln_custom_media_ffmpeg = LineEdit.new()
	ln_custom_media_ffmpeg.name = &"ln_custom_media_ffmpeg"
	ln_custom_media_ffmpeg.editable = false
	ln_custom_media_ffmpeg.selecting_enabled = true
	ln_custom_media_ffmpeg.text = CustomMediaStore.FFMPEG_OGV_COMMAND
	ln_custom_media_ffmpeg.tooltip_text = "Select and copy this command; replace input.mp4 / output.ogv with your file names. ffmpeg is a free tool you install yourself."
	var lb_trigger := _custom_media_wrap_label(&"lb_custom_media_trigger", CUSTOM_MEDIA_TRIGGER_HINT)

	vb_custom_media_list = VBoxContainer.new()
	vb_custom_media_list.name = &"vb_custom_media_list"

	for n: Control in [ck_custom_media_agree, lb_agreement, ln_custom_media_name, row_add, lb_custom_media_status,
			lb_formats, ln_custom_media_ffmpeg, lb_trigger, vb_custom_media_list]:
		vb_custom_media.add_child(n)
	refresh_custom_media_list()
	_refresh_custom_media_gate()

	for n: Control in [hs_custom_media, btn_custom_media_drawer, vb_custom_media]:
		vb.add_child(n)
		vb.move_child(n, at)
		at += 1
	# Collapsed again whenever the window is hidden: closed each time it shows.
	visibility_changed.connect(_on_visibility_changed_custom_media_drawer)
	# Video previews become available at Start.
	if not RS.overlay_activated.is_connected(refresh_custom_media_list):
		RS.overlay_activated.connect(refresh_custom_media_list)
	# Background copies / the startup move: Add buttons off while one runs.
	var store := custom_media_store()
	if store != null and not store.busy_changed.is_connected(_on_custom_media_busy_changed):
		store.busy_changed.connect(_on_custom_media_busy_changed)


func _on_custom_media_busy_changed(_busy: bool) -> void:
	_refresh_custom_media_gate()
	refresh_custom_media_list()


func _custom_media_wrap_label(node_name: StringName, text: String) -> Label:
	var lb := Label.new()
	lb.name = node_name
	lb.text = text
	lb.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	lb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	return lb


## The store the drawer adds to and removes from (RS.custom_media).
func custom_media_store() -> CustomMediaStore:
	return RS.custom_media


## True while the custom media drawer is open.
func is_custom_media_drawer_open() -> bool:
	return vb_custom_media != null and vb_custom_media.visible


## Opens or closes the drawer (same as clicking btn_custom_media_drawer).
func set_custom_media_drawer_open(open: bool) -> void:
	if btn_custom_media_drawer == null:
		return
	if btn_custom_media_drawer.button_pressed != open:
		btn_custom_media_drawer.button_pressed = open # emits toggled
	else:
		_on_btn_custom_media_drawer_toggled(open)


func _on_btn_custom_media_drawer_toggled(toggled_on: bool) -> void:
	vb_custom_media.visible = toggled_on
	btn_custom_media_drawer.text = CUSTOM_MEDIA_DRAWER_OPEN_TEXT if toggled_on else CUSTOM_MEDIA_DRAWER_CLOSED_TEXT


func _on_visibility_changed_custom_media_drawer() -> void:
	if not visible:
		set_custom_media_drawer_open(false)
		set_custom_media_status("", false)
		if ln_custom_media_name != null:
			ln_custom_media_name.text = ""
		if fd_custom_media != null and fd_custom_media.visible:
			fd_custom_media.hide()


func _on_ck_custom_media_agree_toggled(toggled_on: bool) -> void:
	RS.settings.custom_media_copyright_agreed = toggled_on
	RS.mark_settings_dirty()
	set_custom_media_status("", false)
	_refresh_custom_media_gate()


## True when adding is allowed (the copyright agreement is ticked).
func is_custom_media_add_allowed() -> bool:
	return RS.settings.custom_media_copyright_agreed


## Add buttons enabled only with the agreement; the status line shows the gate
## hint while it is missing (unless a newer message is showing).
func _refresh_custom_media_gate() -> void:
	if btn_custom_media_add_audio == null:
		return
	var allowed: bool = is_custom_media_add_allowed()
	var store := custom_media_store()
	var busy: bool = store != null and store.is_busy()
	btn_custom_media_add_audio.disabled = not allowed or busy
	btn_custom_media_add_video.disabled = not allowed or busy
	btn_custom_media_add_audio.tooltip_text = CUSTOM_MEDIA_GATE_HINT if not allowed else (CUSTOM_MEDIA_BUSY_TOOLTIP if busy \
		else "Pick a .wav, .ogg or .mp3 file to copy into the overlay's media folder.")
	btn_custom_media_add_video.tooltip_text = CUSTOM_MEDIA_GATE_HINT if not allowed else (CUSTOM_MEDIA_BUSY_TOOLTIP if busy \
		else "Pick an .ogv (Ogg Theora) video to copy into the overlay's media folder.")
	var moving: bool = busy and store.busy_job() == CustomMediaStore.JOB_MIGRATE
	if not allowed and custom_media_status_text.is_empty():
		_show_custom_media_status(CUSTOM_MEDIA_GATE_HINT, true)
	elif allowed and moving and custom_media_status_text.is_empty():
		_show_custom_media_status(CUSTOM_MEDIA_MOVING_HINT, false)
	elif allowed and lb_custom_media_status.text in [CUSTOM_MEDIA_GATE_HINT, CUSTOM_MEDIA_MOVING_HINT] \
			and custom_media_status_text.is_empty():
		_show_custom_media_status("", false)


## Shows `text` in the status line (red when `error`). "" clears it (then the
## gate hint shows again while the agreement is missing).
func set_custom_media_status(text: String, error: bool) -> void:
	custom_media_status_text = text
	custom_media_status_error = error and not text.is_empty()
	if text.is_empty() and btn_custom_media_add_audio != null and not is_custom_media_add_allowed():
		_show_custom_media_status(CUSTOM_MEDIA_GATE_HINT, true)
		return
	_show_custom_media_status(text, error)


func _show_custom_media_status(text: String, error: bool) -> void:
	if lb_custom_media_status == null:
		return
	lb_custom_media_status.text = text
	lb_custom_media_status.add_theme_color_override(&"font_color", CUSTOM_MEDIA_ERROR_COLOR if error else CUSTOM_MEDIA_OK_COLOR)


## "Add sound" / "Add video": opens the file picker for `kind` ("audio" /
## "video"). Refused (false, the gate hint in the status line, no dialog) until
## the copyright agreement is ticked.
func open_custom_media_picker(kind: String) -> bool:
	if not is_custom_media_add_allowed():
		set_custom_media_status(CUSTOM_MEDIA_GATE_HINT, true)
		return false
	if custom_media_store().is_busy():
		return false # the Add buttons are disabled meanwhile; the status says why
	custom_media_picker_kind = kind
	var filters := PackedStringArray([CUSTOM_MEDIA_VIDEO_FILTER if kind == CustomMediaStore.KIND_VIDEO else CUSTOM_MEDIA_AUDIO_FILTER])
	if custom_media_picker_hook.is_valid():
		custom_media_picker_hook.call(kind, filters)
		return true
	var fd := _custom_media_dialog()
	fd.filters = filters
	fd.title = "Add a video (.ogv)" if kind == CustomMediaStore.KIND_VIDEO else "Add a sound (.wav, .ogg, .mp3)"
	# Its own window (embed_subwindows=false): this window keeps its size.
	fd.popup_centered_ratio(0.6)
	return true


## The picker: open one file anywhere on this PC. The OS dialog where Godot has
## one (Windows; Linux through the XDG desktop portal), Godot's own otherwise.
func _custom_media_dialog() -> FileDialog:
	if fd_custom_media != null:
		return fd_custom_media
	fd_custom_media = FileDialog.new()
	fd_custom_media.name = &"fd_custom_media"
	fd_custom_media.file_mode = FileDialog.FILE_MODE_OPEN_FILE
	fd_custom_media.access = FileDialog.ACCESS_FILESYSTEM
	fd_custom_media.use_native_dialog = true
	fd_custom_media.file_selected.connect(_on_custom_media_file_selected)
	add_child(fd_custom_media)
	return fd_custom_media


## The picker's file_selected. Ignored while this window is hidden: closing the
## config window while the native file picker is still open must not import
## (or save) the file picked afterwards. A coroutine (tests await it): returns
## once the import is done.
func _on_custom_media_file_selected(path: String) -> void:
	if not visible:
		custom_media_picks_ignored += 1
		print("RSWinConfig: custom media pick ignored, the config window is closed")
		return
	await import_custom_media(path)


## Copies the file at `path` into the media folder (named from the name field,
## blank = the file name) in the background, refreshes the list and shows the
## result. A coroutine: `var r: Dictionary = await import_custom_media(path)`
## gives the store's result. While the copy runs the status line says so and
## the window stays usable (RSCustomMedia.import_file_async).
func import_custom_media(path: String) -> Dictionary:
	var store := custom_media_store()
	var display_name: String = ln_custom_media_name.text if ln_custom_media_name != null else ""
	if store.is_busy():
		var busy_r: Dictionary = await store.import_file_async(path, display_name) # refused: code busy
		set_custom_media_status(str(busy_r.error), true)
		return busy_r
	set_custom_media_status("Copying %s..." % path.get_file(), false)
	var r: Dictionary = await store.import_file_async(path, display_name)
	if r.ok:
		if ln_custom_media_name != null and ln_custom_media_name.text == display_name:
			ln_custom_media_name.text = ""
		set_custom_media_status("Added %s '%s'." % [_custom_media_kind_word(str(r.entry.kind)), str(r.entry.name)], false)
	else:
		set_custom_media_status(str(r.error), true)
	_refresh_custom_media_gate()
	refresh_custom_media_list()
	return r


## Remove: stops it if it plays, removes it from the list and deletes its copy.
func remove_custom_media(id: String) -> Dictionary:
	if is_instance_valid(RS.custom_media_player):
		RS.custom_media_player.stop_id(id)
	var r: Dictionary = custom_media_store().remove_entry(id)
	if r.ok:
		var note: String = str(r.get("warning", ""))
		set_custom_media_status(note if not note.is_empty() else "Removed '%s'." % str(r.entry.get("name", "")), not note.is_empty())
	else:
		set_custom_media_status(str(r.error), true)
	refresh_custom_media_list()
	return r


## Preview: plays it now (sounds on the Effects bus; videos on the overlay,
## only once it is started). True when it started.
func preview_custom_media(id: String) -> bool:
	var entry: Dictionary = custom_media_store().find_entry(id)
	if entry.is_empty():
		set_custom_media_status("That item is no longer in the list.", true)
		refresh_custom_media_list()
		return false
	if str(entry.get("kind", "")) == CustomMediaStore.KIND_VIDEO and not RS.overlay_active:
		set_custom_media_status("Video previews play on the overlay once it is started (Save & Start Overlay).", true)
		return false
	if not is_instance_valid(RS.custom_media_player) or not RS.custom_media_player.play_entry(entry):
		var why: String = RS.custom_media_player.last_error if is_instance_valid(RS.custom_media_player) else "no player"
		set_custom_media_status("Could not play '%s': %s" % [str(entry.get("name", "")), why], true)
		return false
	set_custom_media_status("Playing '%s'." % str(entry.get("name", "")), false)
	return true


static func _custom_media_kind_word(kind: String) -> String:
	return "video" if kind == "video" else "sound"


## Rebuilds the item rows from the store: name (cut with an ellipsis, full
## details in its tooltip), Preview and Remove. Entries that can't play (file
## missing, hand-edited) show why and can only be removed.
func refresh_custom_media_list() -> void:
	if vb_custom_media_list == null:
		return
	for c: Node in vb_custom_media_list.get_children():
		vb_custom_media_list.remove_child(c)
		c.queue_free()
	var store := custom_media_store()
	if store == null:
		return
	var entries: Array[Dictionary] = store.list_entries()
	if entries.is_empty():
		var lb := Label.new()
		lb.name = &"lb_custom_media_empty"
		lb.text = "No sounds or videos added yet."
		vb_custom_media_list.add_child(lb)
		return
	for e: Dictionary in entries:
		var id: String = str(e.get("id", ""))
		var problem: String = store.validate_entry(e)
		var kind_word: String = _custom_media_kind_word(str(e.get("kind", "")))
		var row := HBoxContainer.new()
		row.name = "hb_custom_media_%s" % id.validate_node_name()
		row.set_meta(&"custom_media_id", id)
		var lb := Label.new()
		lb.name = &"lb_name"
		lb.text = "%s (%s)" % [str(e.get("name", "?")), kind_word if problem.is_empty() else "can't play"]
		lb.clip_text = true
		lb.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
		lb.size_flags_horizontal = Control.SIZE_EXPAND_FILL
		lb.mouse_filter = Control.MOUSE_FILTER_PASS
		lb.tooltip_text = "%s\n%s, file %s\n%s" % [str(e.get("name", "?")), kind_word, str(e.get("file", "?")),
			("Plays when a channel-point reward titled exactly \"%s\" is redeemed." % str(e.get("name", ""))) if problem.is_empty() else "Can't play: " + problem]
		var btn_preview := Button.new()
		btn_preview.name = &"btn_preview"
		btn_preview.text = "Preview"
		var video_waits: bool = kind_word == "video" and not RS.overlay_active
		btn_preview.disabled = not problem.is_empty() or video_waits
		btn_preview.tooltip_text = "Can't play: " + problem if not problem.is_empty() \
			else ("Available once the overlay is started (Save & Start Overlay)." if video_waits else "Plays it now.")
		# Deferred: both can rebuild the list, i.e. free the row of the button
		# whose `pressed` is being emitted.
		btn_preview.pressed.connect(func() -> void: preview_custom_media.call_deferred(id))
		var btn_remove := Button.new()
		btn_remove.name = &"btn_remove"
		btn_remove.text = "Remove"
		btn_remove.tooltip_text = "Removes it from the list and deletes its copy in the media folder (your original file is not touched)."
		btn_remove.pressed.connect(func() -> void: remove_custom_media.call_deferred(id))
		row.add_child(lb)
		row.add_child(btn_preview)
		row.add_child(btn_remove)
		vb_custom_media_list.add_child(row)


## The list rows (one per entry; the "nothing added" label is not a row).
func custom_media_rows() -> Array[HBoxContainer]:
	var out: Array[HBoxContainer] = []
	if vb_custom_media_list == null:
		return out
	for c: Node in vb_custom_media_list.get_children():
		if c is HBoxContainer and not c.is_queued_for_deletion():
			out.append(c)
	return out
#endregion
