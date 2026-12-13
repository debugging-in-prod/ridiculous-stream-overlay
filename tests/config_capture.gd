# Startup window check on a real display (not --headless), e.g. Xvfb with the
# X11 driver, where the config window is a native window and the main window
# can be minimized. Boots the main scene like the smoke test (network stubbed,
# throwaway user data dir), waits for the config window, prints the main window
# state, the config window's position, size and whether it is native, saves an
# image of the config window to the --capture=<path> user argument, prints
# CAPTURE_OK and quits (CAPTURE_FAIL and exit 1 otherwise, also when the top
# rows of the image are not fully opaque). Use the wrapper:
#   xvfb-run -a bash tests/run_capture.sh <godot> /tmp/config.png [state]
#
# Optional user argument --state=<state> (run_capture.sh arg 3 or CAPTURE_STATE)
# renders the top of the config window in one Twitch state, through the
# RSTwitcher test seams (no network, no auth.conf read or written):
#   fresh      no saved sign-in: button "Connect with Twitcher", no note
#   saved      a saved sign-in at launch: button "Reconnect with Twitcher"
#   connected  stubbed successful connect: "Reconnect with Twitcher" and the
#              "Connected!" note, captured before it fades (its tween paused)
#   error      stubbed failed connect: "Connect with Twitcher" and the
#              "Connect failed: ..." note, captured before it fades
# The window must keep its size through the state change (CAPTURE_FAIL if not).
extends Node

const Isolation := preload("res://tests/test_isolation.gd")
const Smoke := preload("res://tests/smoke_all.gd")
const SETTLE_FRAMES := 30
const STATES: PackedStringArray = ["fresh", "saved", "connected", "error"]


func _ready() -> void:
	# Before the first await: RS creates the relay one frame from now.
	var stub_err := Isolation.stub_network(RS)
	if not stub_err.is_empty():
		_fail(stub_err)
		return
	if not Isolation.is_isolated():
		_fail("user data dir '%s' is not inside RSO_SMOKE_DATA_DIR; run tests/run_capture.sh" % OS.get_user_data_dir())
		return
	var path := _capture_path()
	if path.is_empty():
		_fail("missing user argument --capture=<path> (after --)")
		return
	var state := _user_arg("--state=")
	if not state.is_empty() and not (state in STATES):
		_fail("unknown --state=%s (one of %s)" % [state, ", ".join(STATES)])
		return
	# Before RS.start_everything() resumes, so the launch path (start() ->
	# refresh_twitch_button) already sees the stubbed saved sign-in.
	if not state.is_empty():
		RS.twitcher.saved_sign_in_hook = func() -> bool: return state == "saved"
	await RS.all_started
	if not state.is_empty():
		var state_err: String = await _apply_state(state)
		if not state_err.is_empty():
			_fail(state_err)
			return
	for i in SETTLE_FRAMES:
		await get_tree().process_frame
	await RenderingServer.frame_post_draw

	var root := get_window()
	var wc: RSWinConfig = RS.win_config
	print("CAPTURE display=%s overlay_active=%s" % [DisplayServer.get_name(), RS.overlay_active])
	print("CAPTURE main_window hold=%s held=%s mode=%d ds_mode=%d visible=%s pos=%s size=%s render_gated=%s" % [
		RS.main_window_hold, RS.main_window_held, root.mode, DisplayServer.window_get_mode(DisplayServer.MAIN_WINDOW_ID),
		root.visible, root.position, root.size, RS.is_overlay_render_gated()])
	var native: bool = not wc.is_embedded() and wc.get_window_id() != DisplayServer.INVALID_WINDOW_ID \
		and wc.get_window_id() != DisplayServer.MAIN_WINDOW_ID
	print("CAPTURE config_window visible=%s native=%s window_id=%d pos=%s size=%s size_with_decorations=%s" % [
		wc.visible, native, wc.get_window_id(), wc.position, wc.size, wc.get_size_with_decorations()])
	var theme: Theme = RS.theme
	for type: StringName in [&"PanelContainer", &"ScrollContainer"]:
		var sb: StyleBox = theme.get_stylebox(&"panel", type) if theme != null and theme.has_stylebox(&"panel", type) else null
		print("CAPTURE theme %s.panel {%s}" % [type, Smoke.describe_top_edge(sb)])
	var pnl := wc.get_node(^"pnl_config") as Control
	print("CAPTURE config panel {%s}" % Smoke.describe_top_edge(pnl.get_theme_stylebox(&"panel")))
	print("CAPTURE config opacity transparent=%s transparent_bg=%s FLAG_TRANSPARENT=%s root.transparent_bg=%s natural_height=%d" % [
		wc.transparent, wc.transparent_bg, wc.get_flag(Window.FLAG_TRANSPARENT), root.transparent_bg, wc.natural_height])
	print("CAPTURE config cover window=%s viewport=%s pnl=%s+%s anchors=%s offsets=%s" % [
		wc.size, wc.get_visible_rect().size, pnl.position, pnl.size,
		[pnl.anchor_left, pnl.anchor_top, pnl.anchor_right, pnl.anchor_bottom],
		[pnl.offset_left, pnl.offset_top, pnl.offset_right, pnl.offset_bottom]])

	var img: Image = wc.get_texture().get_image()
	if img == null or img.is_empty():
		_fail("the config window's viewport gave no image")
		return
	# The viewport's own top rows (what Godot renders; a strip the compositor
	# shows outside this image, e.g. between libdecor's title bar and the
	# surface, can't be seen here).
	var rows: int = mini(16, img.get_height())
	var min_alpha := 1.0
	for y in rows:
		for x in img.get_width():
			min_alpha = minf(min_alpha, img.get_pixel(x, y).a)
	print("CAPTURE config top %d rows: min_alpha=%.3f first_pixel=%s" % [rows, min_alpha, img.get_pixel(img.get_width() / 2, 0).to_html()])
	var err := img.save_png(path)
	if err != OK:
		_fail("could not save %s (error %d)" % [path, err])
		return
	print("CAPTURE saved %s (%dx%d)" % [path, img.get_width(), img.get_height()])
	# The window is opaque: any top-row pixel below full alpha would show the
	# desktop through the band under the title bar.
	if min_alpha < 1.0:
		_fail("config window top %d rows are not opaque (min_alpha=%.3f)" % [rows, min_alpha])
		return
	print("CAPTURE_OK")
	get_tree().quit(0)


func _capture_path() -> String:
	return _user_arg("--capture=")


func _user_arg(prefix: String) -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with(prefix):
			return arg.trim_prefix(prefix)
	return ""


## Puts the config window in `state` (see the header) and checks the button,
## the note and that the window kept its size. Returns "" or what is wrong.
func _apply_state(state: String) -> String:
	var wc: RSWinConfig = RS.win_config
	var tw: RSTwitcher = RS.twitcher
	var size_before: Vector2i = wc.size
	var want_button: String = RSWinConfig.TWITCH_RECONNECT_TEXT if state in ["saved", "connected"] \
		else RSWinConfig.TWITCH_CONNECT_TEXT
	var want_note: String = ""
	if state == "connected" or state == "error":
		var succeed: bool = state == "connected"
		tw.authorize_hook = func() -> bool: return succeed
		await wc._on_btn_connect_twitch_pressed()
		# Hold the note at full alpha for the capture (it would start fading after
		# TWITCH_NOTE_HOLD_S).
		if wc.twitch_note_tween != null and wc.twitch_note_tween.is_valid():
			wc.twitch_note_tween.pause()
		want_note = RSWinConfig.TWITCH_NOTE_OK_TEXT if succeed else RSWinConfig.TWITCH_NOTE_ERROR_PREFIX
	var note: Label = wc.lb_twitch_note
	print("CAPTURE state=%s button='%s' note_visible=%s note='%s' note_alpha=%.2f note_rect=%s+%s spacer_h=%.0f size %s -> %s" % [
		state, wc.btn_connect_twitch.text, note.visible, note.text, note.modulate.a,
		note.global_position, note.size, wc.sp_twitch_note.size.y, size_before, wc.size])
	if wc.btn_connect_twitch.text != want_button:
		return "state %s: button reads '%s', want '%s'" % [state, wc.btn_connect_twitch.text, want_button]
	if want_note.is_empty():
		if note.visible:
			return "state %s: note visible ('%s')" % [state, note.text]
	elif not (note.visible and note.text.begins_with(want_note) and note.modulate.a > 0.99):
		return "state %s: note '%s' visible=%s alpha=%.2f, want '%s...'" % [state, note.text, note.visible, note.modulate.a, want_note]
	if wc.size != size_before:
		return "state %s: config window resized %s -> %s" % [state, size_before, wc.size]
	return ""


func _fail(why: String) -> void:
	print("CAPTURE error: %s" % why)
	print("CAPTURE_FAIL")
	get_tree().quit(1)
