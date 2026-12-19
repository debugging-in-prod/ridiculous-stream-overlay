# Startup window check on a real display (not --headless), e.g. Xvfb with the
# X11 driver, where the config window is a native window and the main window
# can be minimized. Boots the main scene like the smoke test (network stubbed,
# throwaway user data dir), waits for the config window, prints the main window
# state, the config window's position, size and whether it is native, saves an
# image of the config window to the --capture=<path> user argument, prints
# CAPTURE_OK and quits (CAPTURE_FAIL and exit 1 otherwise, also when any pixel
# of the captured viewport, not only the top rows, is below full alpha). It
# always prints
#   CAPTURE state=<state|none> height=<h> window=<size> button_rect=<rect>
#     button_size=<size> min_alpha_all=<a> ...
# Use the wrapper:
#   xvfb-run -a bash tests/run_capture.sh <godot> /tmp/config.png [state]
#   CAPTURE_DRIVER=wayland bash tests/run_capture.sh <godot> /tmp/config.png [state]
#
# Optional user argument --state=<state> (run_capture.sh arg 3 or CAPTURE_STATE)
# renders the config window in one Twitch state, through the RSTwitcher test
# seams (no network, no auth.conf read or written). The connect result shows
# inside the Twitch button (RSWinConfig.show_twitch_result); its fade is paused
# and stepped (custom_step) to a fixed point, so every capture is the same:
#   fresh      no saved sign-in: button "Connect with Twitcher"
#   saved      a saved sign-in at launch: button "Reconnect with Twitcher"
#   connected  stubbed successful connect: the button reads "Connected!" in
#              green, held mid-fade (CAPTURE_FADE_AT of the way to the normal
#              font colour)
#   error      stubbed failed connect: red "Connect failed: ..." in the button,
#              held mid-fade the same way
#   settled    stubbed successful connect, fade stepped to the end: the button
#              reads "Reconnect with Twitcher" in the theme's colours
# Before the state is applied the run records the plain fresh layout (no
# saved sign-in, "Connect with Twitcher"): window size and the Twitch button's
# rect. In every state the window height and size and the button rect must be
# exactly those (the config window never resizes after it is shown, and the
# button's size doesn't depend on its text). CAPTURE_FAIL otherwise.
#
# Once the state is reached and drawn it prints
#   CAPTURE_READY state=<state|none> height=<config window height>
# (flushed; also on stderr in release builds) and keeps the window unchanged
# for CAPTURE_HOLD seconds (environment, default 0: capture right away), so an
# external screenshot tool (any compositor's, X11 or Wayland) can capture the
# real window with its frame after that line. Then it saves the viewport image
# and checks it as above.
extends Node

const Isolation := preload("res://tests/test_isolation.gd")
const Smoke := preload("res://tests/smoke_all.gd")
const SETTLE_FRAMES := 30
const STATES: PackedStringArray = ["fresh", "saved", "connected", "error", "settled"]
## Where the connected/error captures hold the fade: this fraction of the way
## from the result colour to the button's normal font colour (clearly green or
## red, but visibly fading).
const CAPTURE_FADE_AT := 0.3

## The plain fresh layout, recorded before the state is applied.
var _base_size := Vector2i.ZERO
var _base_button := Rect2()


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
	var base_err: String = await _record_fresh_base(state)
	if not base_err.is_empty():
		_fail(base_err)
		return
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
	# The state is reached and drawn: tell an external screenshot tool, then keep
	# the window as it is for CAPTURE_HOLD seconds (the result's fade stays
	# paused, nothing resizes) so the real window, with its compositor frame, can
	# be captured from outside. 0 (default) captures right away, as in CI.
	var hold_s: float = _hold_seconds()
	if hold_s < 0.0:
		_fail("CAPTURE_HOLD='%s' is not a number of seconds >= 0" % OS.get_environment("CAPTURE_HOLD"))
		return
	var held_size: Vector2i = wc.size
	var held_text: String = wc.btn_connect_twitch.text
	var held_fade: float = wc.twitch_result_fade
	_print_flushed("CAPTURE_READY state=%s height=%d" % [state if not state.is_empty() else "none", wc.size.y])
	if hold_s > 0.0:
		print("CAPTURE holding %.1fs" % hold_s)
		await get_tree().create_timer(hold_s, true).timeout
		for i in 2:
			await get_tree().process_frame
		await RenderingServer.frame_post_draw
		if wc.size != held_size or not wc.visible or wc.btn_connect_twitch.text != held_text \
				or not is_equal_approx(wc.twitch_result_fade, held_fade):
			_fail("config window changed during the hold: %s -> %s visible=%s button '%s' -> '%s' fade %.2f -> %.2f" % [
				held_size, wc.size, wc.visible, held_text, wc.btn_connect_twitch.text, held_fade, wc.twitch_result_fade])
			return
	print("CAPTURE display=%s overlay_active=%s" % [DisplayServer.get_name(), RS.overlay_active])
	print("CAPTURE main_window hold=%s held=%s mode=%d ds_mode=%d visible=%s pos=%s size=%s render_gated=%s" % [
		RS.main_window_hold, RS.main_window_held, root.mode, DisplayServer.window_get_mode(DisplayServer.MAIN_WINDOW_ID),
		root.visible, root.position, root.size, RS.is_overlay_render_gated()])
	var native: bool = not wc.is_embedded() and wc.get_window_id() != DisplayServer.INVALID_WINDOW_ID \
		and wc.get_window_id() != DisplayServer.MAIN_WINDOW_ID
	print("CAPTURE config_window visible=%s native=%s window_id=%d pos=%s size=%s size_with_decorations=%s" % [
		wc.visible, native, wc.get_window_id(), wc.position, wc.size, wc.get_size_with_decorations()])
	var theme: Theme = wc.theme if wc.theme != null else RS.theme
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
	# Discord invite grid (Media & Chat tab; shown only while that tab is
	# selected, so at launch its rect is the hidden page's): where it is laid
	# out and whether the Discord field is fully inside the window.
	var gc := wc.gc_media_fields as Control
	var win_rect := Rect2(Vector2.ZERO, Vector2(wc.size))
	print("CAPTURE config fields grid=%s discord_field=%s discord_inside_window=%s discord_text='%s'" % [
		str(gc.get_global_rect()) if gc != null else "none", wc.ln_discord_url.get_global_rect(),
		win_rect.encloses(wc.ln_discord_url.get_global_rect()), wc.ln_discord_url.text])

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
	# The whole viewport: a region left undrawn would show here as alpha below 1
	# (a stale compositor region outside the viewport still can't be seen from
	# inside Godot).
	var min_alpha_all := 1.0
	for y in img.get_height():
		for x in img.get_width():
			min_alpha_all = minf(min_alpha_all, img.get_pixel(x, y).a)
	var btn: Button = wc.btn_connect_twitch
	var btn_rect := Rect2(btn.global_position, btn.size)
	print("CAPTURE state=%s height=%d window=%s button_rect=%s button_size=%s min_alpha_all=%.3f image=%dx%d button='%s' colour=%s fade=%.2f fresh_height=%d fresh_window=%s fresh_button_rect=%s" % [
		state if not state.is_empty() else "none", wc.size.y, wc.size, btn_rect, btn.size, min_alpha_all,
		img.get_width(), img.get_height(), btn.text, btn.get_theme_color(&"font_color").to_html(), wc.twitch_result_fade,
		_base_size.y, _base_size, _base_button])
	var err := img.save_png(path)
	if err != OK:
		_fail("could not save %s (error %d)" % [path, err])
		return
	print("CAPTURE saved %s (%dx%d)" % [path, img.get_width(), img.get_height()])
	# The window is opaque: any pixel below full alpha would show the desktop
	# through it (the band under the title bar, or a strip left by a resize).
	if min_alpha < 1.0:
		_fail("config window top %d rows are not opaque (min_alpha=%.3f)" % [rows, min_alpha])
		return
	if min_alpha_all < 1.0:
		_fail("config window viewport is not opaque everywhere (min_alpha_all=%.3f)" % min_alpha_all)
		return
	if img.get_height() != wc.size.y:
		_fail("captured viewport height %d differs from the window height %d" % [img.get_height(), wc.size.y])
		return
	if wc.size.y != _base_size.y or wc.size != _base_size:
		_fail("config window %s differs from the plain fresh window %s (height %d vs %d)" % [wc.size, _base_size, wc.size.y, _base_size.y])
		return
	if not btn_rect.position.is_equal_approx(_base_button.position) or not btn_rect.size.is_equal_approx(_base_button.size):
		_fail("Twitch button rect %s differs from the plain fresh one %s" % [btn_rect, _base_button])
		return
	print("CAPTURE_OK")
	get_tree().quit(0)


func _capture_path() -> String:
	return _user_arg("--capture=")


## CAPTURE_HOLD in seconds (unset or empty: 0; -1 when it is not a number >= 0).
func _hold_seconds() -> float:
	var raw := OS.get_environment("CAPTURE_HOLD").strip_edges()
	if raw.is_empty():
		return 0.0
	if not raw.is_valid_float() or raw.to_float() < 0.0:
		return -1.0
	return raw.to_float()


## print() flushes stdout only when application/run/flush_stdout_on_print is on
## (default in debug/editor builds, off in release templates). On a release
## build the line also goes to stderr, which is never buffered, so a tool
## watching the output sees it right away.
func _print_flushed(line: String) -> void:
	print(line)
	if not OS.is_debug_build():
		printerr(line)


func _user_arg(prefix: String) -> String:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with(prefix):
			return arg.trim_prefix(prefix)
	return ""


## Records the plain fresh layout (no saved sign-in: "Connect with Twitcher")
## that every state is compared with: the window size and the Twitch button's
## rect. For --state=saved it first checks the launch label ("Reconnect with
## Twitcher", from the stubbed saved sign-in), shows the fresh label for the
## measurement, then puts the saved one back. Returns "" or what is wrong.
func _record_fresh_base(state: String) -> String:
	var wc: RSWinConfig = RS.win_config
	var tw: RSTwitcher = RS.twitcher
	var btn: Button = wc.btn_connect_twitch
	var launch_text: String = btn.text
	var want_launch: String = RSWinConfig.TWITCH_RECONNECT_TEXT if state == "saved" else RSWinConfig.TWITCH_CONNECT_TEXT
	if launch_text != want_launch:
		return "at launch the Twitch button reads '%s', want '%s'" % [launch_text, want_launch]
	var hook: Callable = tw.saved_sign_in_hook
	tw.saved_sign_in_hook = func() -> bool: return false
	wc.refresh_twitch_button()
	for i in 3:
		await get_tree().process_frame
	_base_size = wc.size
	_base_button = Rect2(btn.global_position, btn.size)
	var fresh_text: String = btn.text
	tw.saved_sign_in_hook = hook
	wc.refresh_twitch_button()
	print("CAPTURE fresh base height=%d window=%s button_rect=%s button='%s' launch_button='%s'" % [
		_base_size.y, _base_size, _base_button, fresh_text, launch_text])
	if fresh_text != RSWinConfig.TWITCH_CONNECT_TEXT:
		return "fresh button reads '%s', want '%s'" % [fresh_text, RSWinConfig.TWITCH_CONNECT_TEXT]
	return ""


## Puts the config window in `state` (see the header) and checks the button's
## text and colour. The window size and the button rect are checked against the
## fresh base after the capture. Returns "" or what is wrong.
func _apply_state(state: String) -> String:
	var wc: RSWinConfig = RS.win_config
	var tw: RSTwitcher = RS.twitcher
	var btn: Button = wc.btn_connect_twitch
	# Theme colour, read with no result showing (no overrides).
	wc.clear_twitch_result()
	var theme_font: Color = btn.get_theme_color(&"font_color")
	var want_text: String = RSWinConfig.TWITCH_CONNECT_TEXT
	var prefix_only := false
	var want_color: Color = theme_font
	match state:
		"saved", "settled":
			want_text = RSWinConfig.TWITCH_RECONNECT_TEXT
		"connected":
			want_text = RSWinConfig.TWITCH_RESULT_OK_TEXT
			want_color = RSWinConfig.TWITCH_RESULT_OK_COLOR.lerp(theme_font, CAPTURE_FADE_AT)
		"error":
			want_text = RSWinConfig.TWITCH_RESULT_ERROR_PREFIX
			prefix_only = true
			want_color = RSWinConfig.TWITCH_RESULT_ERROR_COLOR.lerp(theme_font, CAPTURE_FADE_AT)
	if state in ["connected", "error", "settled"]:
		var succeed: bool = state != "error"
		tw.authorize_hook = func() -> bool: return succeed
		await wc._on_btn_connect_twitch_pressed()
		var tween: Tween = wc.twitch_result_tween
		if tween == null or not tween.is_valid():
			return "state %s: no result fade after the connect" % state
		# Deterministic: paused at once, then stepped (never left to run).
		tween.pause()
		if state == "settled":
			tween.custom_step(RSWinConfig.TWITCH_RESULT_FADE_S + 0.1)
		else:
			tween.custom_step(RSWinConfig.TWITCH_RESULT_FADE_S * CAPTURE_FADE_AT)
	var color: Color = btn.get_theme_color(&"font_color")
	print("CAPTURE state=%s button='%s' colour=%s want_colour=%s fade=%.2f showing=%s tween=%s" % [
		state, btn.text, color.to_html(), want_color.to_html(), wc.twitch_result_fade, wc.is_twitch_result_showing(),
		wc.twitch_result_tween])
	var text_ok: bool = (btn.text.begins_with(want_text) and btn.text.length() > want_text.length()) if prefix_only \
		else btn.text == want_text
	if not text_ok:
		return "state %s: button reads '%s', want '%s%s'" % [state, btn.text, want_text, "..." if prefix_only else ""]
	if not _color_near(color, want_color, 0.02):
		return "state %s: button colour %s, want %s" % [state, color.to_html(), want_color.to_html()]
	if state in ["connected", "error"] and not (wc.is_twitch_result_showing() and is_equal_approx(wc.twitch_result_fade, CAPTURE_FADE_AT)):
		return "state %s: result not held mid-fade (fade %.2f, want %.2f)" % [state, wc.twitch_result_fade, CAPTURE_FADE_AT]
	if state == "settled" and (wc.is_twitch_result_showing() or wc.twitch_result_tween != null):
		return "state settled: result still showing"
	return ""


static func _color_near(a: Color, b: Color, tol: float) -> bool:
	return absf(a.r - b.r) <= tol and absf(a.g - b.g) <= tol and absf(a.b - b.b) <= tol and absf(a.a - b.a) <= tol


func _fail(why: String) -> void:
	print("CAPTURE error: %s" % why)
	print("CAPTURE_FAIL")
	get_tree().quit(1)
