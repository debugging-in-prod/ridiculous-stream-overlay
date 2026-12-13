extends Window
class_name RSWinConfig

@onready var lb_twitch_login: Label = %lb_twitch_login
## "Connect with Twitcher", or "Reconnect with Twitcher" once a sign-in is saved
## (refresh_twitch_button). The connect result shows briefly in lb_twitch_note.
@onready var btn_connect_twitch: Button = %btn_connect_twitch
## Its status (env/file override, no token, relay state) is the tooltip
## (refresh_relay_status); there is no status label under it.
@onready var ln_device_token: LineEdit = %ln_device_token
@onready var ck_chat_notifications: CheckButton = %ck_chat_notifications
@onready var ck_names_on_screen: CheckButton = %ck_names_on_screen
@onready var ck_event_alerts: CheckButton = %ck_event_alerts
@onready var ck_slots_widget: CheckButton = %ck_slots_widget
@onready var ck_kevin_channel_extras: CheckButton = %ck_kevin_channel_extras
## Primary button: "Save & Start Overlay" at launch, "Save & Return" once the
## overlay is running (refresh_primary_button). The only save button: it also
## commits the device token field (formerly "Save & Reconnect").
@onready var btn_primary: Button = %btn_primary
const PRIMARY_START_TEXT := "Save & Start Overlay"
const PRIMARY_RETURN_TEXT := "Save & Return"


## Built in code (not in win_config.tscn): pnl_config/scr wraps the margin
## container, so every row stays reachable by scrolling when
## RSUtl.fit_and_center_window_to_display shrinks the window on a small display.
## Both directions scroll only when the content doesn't fit. Horizontal is AUTO
## too: if display or font scaling makes a row wider than the window, it stays
## reachable by scrolling instead of being clipped. At the normal size the
## content fits and no horizontal scrollbar shows.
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
	# window kept the size it was mapped with). The one exception is the Twitch
	# connect note: one grow when it shows, one shrink once it has faded
	# (_set_twitch_note_in_layout, recorded in twitch_note_resizes).
	visible = false


func _ready() -> void:
	# close_requested (X) is handled by RSMain._on_config_close_requested: quit
	# before the overlay is started, back to the overlay without saving after.
	# pnl_config and scr keep the theme's own "panel" styles
	# (ui/ridiculous_stream_main.theme, inherited from the RSMain root), as at
	# 44d70fa: don't override them.
	_wrap_in_scroll()
	# Closing or hiding the window (X, Save & Start, Save & Return) drops the
	# Twitch connect note and its fade and gives its line back (on the hidden
	# window).
	visibility_changed.connect(_on_visibility_changed_note)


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


## Populates the controls from the saved settings. Called by RSMain.start_everything()
## rather than from _ready(): child _ready() runs before RSMain._ready(), so at that
## point RS.settings is still the in-memory default and has not been loaded from disk.
func start() -> void:
	ck_chat_notifications.set_pressed_no_signal(RS.settings.chat_notifications_enabled)
	ck_names_on_screen.set_pressed_no_signal(RS.settings.names_on_screen_enabled)
	ck_event_alerts.set_pressed_no_signal(RS.settings.event_alerts_enabled)
	ck_slots_widget.set_pressed_no_signal(RS.settings.slots_widget_enabled)
	ck_kevin_channel_extras.set_pressed_no_signal(RS.settings.kevin_channel_extras)
	# Sized to all of this by fit_to_content(), before the window is first shown.
	_build_twitch_note()
	_build_settings_warning()
	_build_thanks_controls()
	_build_goal_bar_controls()
	_build_goal_unlock_controls()
	ln_device_token.text = RS.settings.nivek_device_token
	if RS.nivek_relay:
		RS.nivek_relay.status_changed.connect(refresh_relay_status)
	refresh_relay_status()
	# Reflect the Twitch connection: which login's chat we'll subscribe to
	# (RS.settings.broadcaster_name -- see RSTwitcher.apply_chat_identity) and,
	# in the button text, whether a sign-in is saved. connected_to_twitch /
	# connect_failed also fire for the connect at Start (auto_connect or a saved
	# sign-in); the note shows for those only while this window is open.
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
	if ln_device_token.text.strip_edges() != RS.settings.nivek_device_token:
		apply_device_token()
	else:
		RS.save_settings()
	# Hiding the window drops the Twitch note (_on_visibility_changed_note) while
	# it is hidden, so the window gives the note's line back off screen, not as a
	# resize right before it disappears. The call after is a no-op safety net.
	RS.enter_overlay_mode()
	clear_twitch_note()


## X while the overlay is running: what was not saved is dropped. The device
## token field goes back to the saved token. (Toggles write RS.settings when
## clicked and are saved by the debounced autosave, as before.)
func discard_unsaved() -> void:
	ln_device_token.text = RS.settings.nivek_device_token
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
const TWITCH_NOTE_OK_TEXT := "Connected!"
const TWITCH_NOTE_ERROR_PREFIX := "Connect failed: "
## The note stays fully visible this long, then fades out over TWITCH_NOTE_FADE_S
## in place, and only then leaves the layout (show_twitch_note).
const TWITCH_NOTE_HOLD_S := 3.0
const TWITCH_NOTE_FADE_S := 0.6
## The theme has no success/error colours; a readable green and red on the dark
## panel (same kind of fixed tint as lb_settings_warning).
const TWITCH_NOTE_OK_COLOR := Color(0.45, 0.88, 0.5)
const TWITCH_NOTE_ERROR_COLOR := Color(1.0, 0.47, 0.42)

## The connect note ("Connected!" / "Connect failed: ..."), built in code
## (_build_twitch_note) and placed in the VBox right under btn_connect_twitch.
## Hidden, and so out of the layout (no blank line), except while a note shows:
## then it takes its line in the layout and the window grows by the space it
## takes (its height plus one VBox separation, in the VBox's whole pixels, so
## within 1 px of that; _set_twitch_note_in_layout). One line: a long reason is cut with an
## ellipsis, so its height never depends on the text. Ignores the mouse.
var lb_twitch_note: Label
## The note's hold + fade (null when no note is fading).
var twitch_note_tween: Tween
## Pixels the window actually grew by for the note (its height read back after
## the size set, minus the height before), given back when it leaves the layout
## (0 while no note is in the layout, or when there was no room to grow, see
## _twitch_note_grow_room).
var twitch_note_grow: int = 0
## Every resize the note made, in order, as [from: Vector2i, to: Vector2i]. These
## are the only sanctioned resizes of the shown config window (one grow when the
## note enters the layout, one shrink when it leaves); the smoke check
## config_shown_once fails on any other.
var twitch_note_resizes: Array = []
var _twitch_connecting := false


func _on_btn_connect_twitch_pressed() -> void:
	if _twitch_connecting:
		return
	_twitch_connecting = true
	btn_connect_twitch.disabled = true
	# A note already showing keeps its line (blank) until the result replaces it:
	# no shrink and grow again in between.
	_blank_twitch_note()
	var ok: bool = false
	if RS.overlay_active:
		# connect_to_twitch() applies the chat identity, runs the OAuth setup, and
		# (via the fix in RSTwitcher) subscribes to channel.chat.message so local
		# chat commands work. It is idempotent enough to re-run from this button.
		ok = await RS.twitcher.connect_to_twitch()
	else:
		# Before the overlay is started: sign in only. EventSub and chat start
		# with the overlay (RSTwitcher.start, which then connects).
		ok = await RS.twitcher.authorize()
	_twitch_connecting = false
	btn_connect_twitch.disabled = false
	refresh_twitch_identity()
	refresh_twitch_button()
	if ok:
		show_twitch_note(TWITCH_NOTE_OK_TEXT, true)
	else:
		show_twitch_note(twitch_error_text(RS.twitcher.last_connect_error), false)


## "Connect failed: <reason>", one short line (the reason comes from
## RSTwitcher and never holds a token or secret).
static func twitch_error_text(reason: String) -> String:
	var r := reason.strip_edges()
	if r.is_empty():
		r = "unknown error"
	return TWITCH_NOTE_ERROR_PREFIX + r.left(60)


## Connect at Start or from elsewhere while this window is open: same note as
## the button. The button's own attempt shows its note itself.
func _on_twitch_connected() -> void:
	refresh_twitch_button()
	if not _twitch_connecting:
		show_twitch_note(TWITCH_NOTE_OK_TEXT, true)


func _on_twitch_connect_failed(reason: String) -> void:
	refresh_twitch_button()
	if not _twitch_connecting:
		show_twitch_note(twitch_error_text(reason), false)


## "Reconnect with Twitcher" once a sign-in is saved (user://auth.conf) or was
## made this session, "Connect with Twitcher" otherwise
## (RSTwitcher.has_saved_sign_in). The tooltip says what the button does now.
func refresh_twitch_button() -> void:
	if not is_node_ready():
		return
	btn_connect_twitch.text = TWITCH_RECONNECT_TEXT if RS.twitcher.has_saved_sign_in() else TWITCH_CONNECT_TEXT
	btn_connect_twitch.tooltip_text = "Reconnects Twitch chat and events." if RS.overlay_active \
		else "Signs in to Twitch. Chat and events connect when the overlay starts."


func _build_twitch_note() -> void:
	if lb_twitch_note != null:
		return
	var vb := btn_connect_twitch.get_parent() as Container
	lb_twitch_note = Label.new()
	lb_twitch_note.name = &"lb_twitch_note"
	lb_twitch_note.mouse_filter = Control.MOUSE_FILTER_IGNORE
	# One line, never wider than the VBox: clip_text keeps the label's minimum
	# width at 0, so a long reason is cut with an ellipsis instead of widening the
	# content, and its height stays one line whatever the text.
	lb_twitch_note.autowrap_mode = TextServer.AUTOWRAP_OFF
	lb_twitch_note.clip_text = true
	lb_twitch_note.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lb_twitch_note.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lb_twitch_note.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lb_twitch_note.visible = false
	lb_twitch_note.modulate.a = 0.0
	vb.add_child(lb_twitch_note)
	vb.move_child(lb_twitch_note, btn_connect_twitch.get_index() + 1)


## Shows `text` under the Twitch button (green when `ok`, red otherwise) for
## TWITCH_NOTE_HOLD_S, then fades it out over TWITCH_NOTE_FADE_S while it keeps
## its line, then takes it out of the layout. Not shown while this window is
## hidden. The window grows once when the note enters the layout and shrinks
## once when it leaves (_set_twitch_note_in_layout); a note replacing one that
## is still showing (success, then an error) keeps the line and resizes nothing.
func show_twitch_note(text: String, ok: bool) -> void:
	_stop_twitch_note_tween()
	if lb_twitch_note == null:
		return
	if not visible:
		clear_twitch_note()
		return
	lb_twitch_note.text = text
	lb_twitch_note.add_theme_color_override(&"font_color", TWITCH_NOTE_OK_COLOR if ok else TWITCH_NOTE_ERROR_COLOR)
	lb_twitch_note.modulate.a = 1.0
	_set_twitch_note_in_layout(true)
	twitch_note_tween = lb_twitch_note.create_tween()
	twitch_note_tween.tween_interval(TWITCH_NOTE_HOLD_S)
	twitch_note_tween.tween_property(lb_twitch_note, ^"modulate:a", 0.0, TWITCH_NOTE_FADE_S)
	twitch_note_tween.tween_callback(_on_twitch_note_faded)


## End of the fade: only now does the note leave the layout (one shrink). The
## finishing tween is let go, not killed from inside its own callback.
func _on_twitch_note_faded() -> void:
	twitch_note_tween = null
	lb_twitch_note.modulate.a = 0.0
	_set_twitch_note_in_layout(false)


## Drops the note at once (out of the layout, the window back to its height)
## and stops its fade. Hiding the window does this while it is hidden.
func clear_twitch_note() -> void:
	_stop_twitch_note_tween()
	if lb_twitch_note != null:
		lb_twitch_note.modulate.a = 0.0
		_set_twitch_note_in_layout(false)


## Stops the fade and makes the note invisible but keeps its line, so the next
## show_twitch_note reuses it without a resize.
func _blank_twitch_note() -> void:
	_stop_twitch_note_tween()
	if lb_twitch_note != null:
		lb_twitch_note.modulate.a = 0.0


func _stop_twitch_note_tween() -> void:
	if twitch_note_tween != null and twitch_note_tween.is_valid():
		twitch_note_tween.kill()
	twitch_note_tween = null


## Puts the note in or out of the layout and resizes the window for it in the
## same call, so no frame is drawn with the note laid out in the old size (a
## scrollbar for a frame) or with a blank line left over.
## The space it takes is measured with content_height(), the measure
## fit_to_content() sizes the window with: a container's minimum size is
## invalidated synchronously when a child is shown or hidden, so no layout pass
## is needed. That space is whole pixels and can be up to 1 px less than the
## label's own height + separation: BoxContainer sums and lays out its
## children's minimum sizes as integers (Godot 4.6 box_container.cpp,
## get_minimum_size / _resort), so a 23.75 px note line moves the rows below it
## by 23 + 8 = 31 px and the label overhangs 0.75 px into the separation gap.
## The window grows by that measured space (twitch_note_grow_px rounds any
## fraction left from padding up). twitch_note_grow stores the size change the
## window actually made (read back after the set, in case the window clamps it)
## and the shrink gives back exactly that, so the window returns to exactly its
## old height. The window keeps its width and position and grows downward.
## This is the one sanctioned resize of the config window after it was first
## shown (see _init): a single size set per transition, never during the fade.
## Hiding the window runs the shrink while it is hidden (its native window is
## gone then), so it reopens at its normal height.
func _set_twitch_note_in_layout(in_layout: bool) -> void:
	if lb_twitch_note.visible == in_layout:
		return
	if in_layout:
		var before_h: float = content_height_f()
		lb_twitch_note.show()
		var want: int = _twitch_note_grow_room(twitch_note_grow_px(content_height_f() - before_h))
		twitch_note_grow = 0
		if want > 0:
			var from_h: int = size.y
			_resize_for_twitch_note(from_h + want)
			twitch_note_grow = size.y - from_h
	else:
		lb_twitch_note.hide()
		if twitch_note_grow != 0:
			_resize_for_twitch_note(size.y - twitch_note_grow)
		twitch_note_grow = 0


## How much of `step` (the note's line) the window grows by: all of it, unless
## the window is maximized or fullscreen (not resized; the scroll container takes
## the line) or growing downward would pass the bottom of the usable screen area
## (then only what fits; the content scrolls).
func _twitch_note_grow_room(step: int) -> int:
	if step <= 0 or mode != Window.MODE_WINDOWED:
		return 0
	var max_h: int = _twitch_note_max_height()
	if max_h <= 0:
		return step
	return clampi(max_h - size.y, 0, step)


## Tallest the window may get without passing the bottom of the usable screen
## area (0: no screen information, e.g. headless). Wayland gives no window
## position, so the cap there is the output height, as in
## RSUtl.fit_and_center_window_to_display.
func _twitch_note_max_height() -> int:
	var deco_h: int = get_size_with_decorations().y - size.y
	if DisplayServer.get_name() == "Wayland":
		var screen_h: int = DisplayServer.screen_get_size(RSDisplay.overlay_screen_index()).y
		return screen_h - deco_h if screen_h > 0 else 0
	var usable := DisplayServer.screen_get_usable_rect(current_screen)
	if usable.size.y <= 0:
		return 0
	return usable.end.y - get_position_with_decorations().y - deco_h


## One size set (height only), recorded in twitch_note_resizes.
func _resize_for_twitch_note(height: int) -> void:
	var from: Vector2i = size
	if height == from.y:
		return
	size = Vector2i(from.x, height)
	twitch_note_resizes.append([from, size])


func _on_visibility_changed_note() -> void:
	if not visible:
		clear_twitch_note()


## Shows the Twitch login whose chat will be connected -- the broadcaster the
## overlay subscribes to (RS.settings.broadcaster_name).
func refresh_twitch_identity() -> void:
	if not is_node_ready():
		return
	var login: String = RS.settings.broadcaster_name
	if login.is_empty():
		lb_twitch_login.text = "Twitch chat: (no account configured)"
	else:
		lb_twitch_login.text = "Twitch chat: %s" % login


#endregion


#region Device token
func _on_ln_device_token_text_submitted(_new_text: String) -> void:
	apply_device_token()


## Saves the token; once the overlay is running, also reconnects the relay with
## it and re-points the cheer consumers (enabling the relay changes what
## RSMain.cheer_source() returns). Before Start the relay is not running: it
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
	refresh_relay_status()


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


## Kevin's channel-specific triggers (see RSSettings.kevin_channel_extras).
func _on_ck_kevin_channel_extras_toggled(toggled_on: bool) -> void:
	RS.settings.kevin_channel_extras = toggled_on
	RS.mark_settings_dirty()


func _on_btn_debug_pressed() -> void:
	RS.debug_view.visible = !RS.debug_view.visible
#endregion


#region Settings warning
# Built in code. Shown at the top of the window only when RSLoader blocked
# settings saves at boot (settings.tres or settings.ini could not be read, see
# RSMain.load_settings), so the user knows their file was kept and why their
# saved values are missing.
# With no warning the label is hidden AND kept out of the content container
# (not a child of vb), so it can never reserve layout space: no empty band
# above "Twitch chat:". It goes into vb, at the top, only when there is a
# warning to show (refresh_settings_warning).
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
	var vb := lb_twitch_login.get_parent() as Container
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
			text = "Your settings file could not be read. It was not changed, and nothing will be saved until you restart.\nFile: %s\n%s\nFix or restore the file (or delete it to start fresh), then restart the overlay." % [
				RSSettings.get_settings_filepath(),
				("Backup copy: %s" % backup) if not backup.is_empty() else "A backup copy could not be written.",
			]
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
# Built in code (not in win_config.tscn), right below the Kevin extras toggle.
# Each handler sets its RSSettings field and calls RS.mark_settings_dirty().
# Every row's minimum width must stay under the window's content width
# (460 - 2*16 margin - scrollbar, about 400 px), or a horizontal scrollbar
# appears (scr scrolls sideways instead of clipping). Hence short texts and at
# most one setting per row.
var ck_thanks: CheckButton
var opt_thanks_position: OptionButton
var sp_thanks_duration: SpinBox
var sp_thanks_min_bits: SpinBox
var btn_thanks_preview: Button
## Window height that shows every row without scrolling, measured by
## fit_to_content() before the window is first shown (0 until then). The fit to
## the screen may still make the window smaller than this.
var natural_height: int = 0


func _build_thanks_controls() -> void:
	if ck_thanks != null:
		return
	var vb := ck_kevin_channel_extras.get_parent() as Container
	var at: int = ck_kevin_channel_extras.get_index() + 1

	ck_thanks = CheckButton.new()
	ck_thanks.name = &"ck_thanks"
	ck_thanks.text = "Viewer thanks banner"
	ck_thanks.tooltip_text = "Thanks banner naming the viewer for cheers, power-ups and extension purchases."
	ck_thanks.set_pressed_no_signal(RS.settings.thanks_enabled)
	ck_thanks.toggled.connect(_on_ck_thanks_toggled)

	var row_pos := HBoxContainer.new()
	row_pos.name = &"hb_thanks_position"
	opt_thanks_position = OptionButton.new()
	opt_thanks_position.name = &"opt_thanks_position"
	opt_thanks_position.add_item("Bottom centre")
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

	for n: Control in [ck_thanks, row_pos, row_dur, row_bits]:
		vb.add_child(n)
		vb.move_child(n, at)
		at += 1


## Height the window needs to show every row without scrolling: the margin
## container's minimum height plus the panel and scroll container padding.
## Autowrapped labels report their real height only at their final width (after
## a layout pass, or after fit_to_content() gave them that width).
func content_height() -> int:
	return ceili(content_height_f())


## content_height() before rounding up to whole pixels (minimum sizes can be
## fractional, e.g. a label's font line height).
func content_height_f() -> float:
	var pnl := scr_config.get_parent() as PanelContainer
	var mrg := get_node(^"pnl_config/scr/mrg") as Control
	var h: float = mrg.get_combined_minimum_size().y
	if pnl.has_theme_stylebox(&"panel"):
		h += pnl.get_theme_stylebox(&"panel").get_minimum_size().y
	if scr_config.has_theme_stylebox(&"panel"):
		h += scr_config.get_theme_stylebox(&"panel").get_minimum_size().y
	return h


## Whole pixels the window asks to grow by for a content-height step of `step`
## px: rounded up, so no sub-pixel part of the content is clipped (a hair of
## float noise above a whole number does not add a pixel). The shrink gives back
## what the window actually grew by (twitch_note_grow), not this value.
static func twitch_note_grow_px(step: float) -> int:
	return ceili(step - 0.01)


## Minimum width of the scrolled content (the margin container).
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


## Sizes the window to its content (natural_height), so a large screen shows no
## scrollbar, then RSUtl.fit_and_center_window_to_display shrinks it to the
## usable area on a small display (scr scrolls the rest) and centres it.
## RSMain.start_everything calls it after start() and BEFORE the window is first
## shown, so the native window is created at this size (see _init). It works on
## the hidden window: containers don't lay out hidden children, but minimum
## sizes don't need a layout pass, except for the autowrapped labels, which are
## given here the width they get once shown (the content width without a
## scrollbar).
func fit_to_content() -> void:
	var pnl := scr_config.get_parent() as PanelContainer
	var mrg := get_node(^"pnl_config/scr/mrg") as MarginContainer
	var w: float = size.x
	if pnl.has_theme_stylebox(&"panel"):
		w -= pnl.get_theme_stylebox(&"panel").get_minimum_size().x
	if scr_config.has_theme_stylebox(&"panel"):
		w -= scr_config.get_theme_stylebox(&"panel").get_minimum_size().x
	w -= mrg.get_theme_constant(&"margin_left") + mrg.get_theme_constant(&"margin_right")
	for c: Node in (lb_twitch_login.get_parent() as Container).get_children():
		var lb := c as Label
		if lb != null and lb.visible and lb.autowrap_mode != TextServer.AUTOWRAP_OFF:
			lb.size = Vector2(w, lb.size.y)
			lb.update_minimum_size()
	natural_height = maxi(content_height(), min_size.y)
	size.y = natural_height
	RSUtl.fit_and_center_window_to_display(self)


func _thanks_caption(text: String) -> Label:
	var lb := Label.new()
	lb.text = text
	return lb


func _on_ck_thanks_toggled(toggled_on: bool) -> void:
	RS.settings.thanks_enabled = toggled_on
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
# Built in code right below the thanks rows, with the same rules (see the
# Viewer thanks region): one setting per row, short texts, each row's minimum
# width well under ~400 px. Called from start() right after
# _build_thanks_controls(), before fit_to_content() measures the height.
var ck_goal_bar: CheckButton
var opt_goal_bar_position: OptionButton


func _build_goal_bar_controls() -> void:
	if ck_goal_bar != null:
		return
	var row_after := sp_thanks_min_bits.get_parent() as Control
	var vb := row_after.get_parent() as Container
	var at: int = row_after.get_index() + 1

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

	for n: Control in [ck_goal_bar, row_pos]:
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
# Two toggles right below the goal bar rows, same rules as above. Called from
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
