extends Node
class_name RSRoulette
## Roulette wheel widget (nivek relay kind "roulette"). Created in code under
## Modules by RSMain.start_everything (RS.roulette) and started with the other
## event consumers in RSMain._start_sources (never at launch).
##
## nivek picks the pocket and settles the bet before it sends the event; the
## overlay only animates it: a procedurally drawn European single-zero wheel
## (RouletteWheel._draw, no image files or emoji fonts, so it looks the same on
## Windows and Linux) spins and stops with the server's pocket under the
## pointer, then shows who bet what, the pocket and colour, and on a win the
## payout. Mirrors RSSlots: deduped by spin_id, spins older than 30 s dropped
## (RSSlots.slots_stale_reason), queue of one (newest replaces the waiting
## spin). Generic (not behind kevin_channel_extras); gated by
## RS.settings.roulette_widget_enabled.

static var _log: TwitchLogger = TwitchLogger.new(&"RSRoulette")

const ROULETTE_GROUP := &"rs_roulette"
# Above the slots widget (102) and the thanks banner (103), below
# JumpscareLayer (128). It sits on the right edge below the slots corner, so it
# never covers either.
const ROULETTE_LAYER := 104
# Pocket order of a European single-zero wheel, clockwise from 0.
const ROULETTE_ORDER: Array[int] = [0, 32, 15, 19, 4, 21, 2, 25, 17, 34, 6, 27, 13, 36, 11, 30,
	8, 23, 10, 5, 24, 16, 33, 1, 20, 14, 31, 9, 22, 18, 29, 7, 28, 12, 35, 3, 26]
const ROULETTE_REDS: Array[int] = [1, 3, 5, 7, 9, 12, 14, 16, 18, 19, 21, 23, 25, 27, 30, 32, 34, 36]
const ROULETTE_POCKETS := 37
const ROULETTE_BET_TYPES: Array[String] = ["straight", "red", "black", "even", "odd"]
# Layout at 1080p (fit 1). Right edge, below the slots corner (its win glow
# ends at y 345.6) and above the thanks banner (y 912), clear of the event
# alerts' text (centered, y 80..440) at the right edge.
const ROULETTE_SIZE := Vector2(340.0, 470.0)
const ROULETTE_MARGIN := 58.0 # gap to the right edge
const ROULETTE_TOP := 380.0
const ROULETTE_REF := Vector2(1920.0, 1080.0) # the widget shrinks below this
const ROULETTE_WHEEL_D := 300.0
const ROULETTE_WHEEL_Y := 84.0
const ROULETTE_PAD := 12.0
const ROULETTE_FONT_NAME := 28
const ROULETTE_FONT_BET := 22
const ROULETTE_FONT_RESULT := 30
const ROULETTE_OUTLINE := 8
const ROULETTE_GOLD := Color("ffd23f")
const ROULETTE_RED := Color("c8102e")
const ROULETTE_BLACK := Color("1a1a1f")
const ROULETTE_GREEN := Color("0f8a3c")
# Reused slots sounds (original, synthesized; see docs/FEATURES.md), same
# volume as the slots widget. Spin plays from the start of the spin, win at the
# reveal of a win. A loss gets no sound beyond the spin.
const ROULETTE_SFX_SPIN := "res://local_res/slots/spin.ogg"
const ROULETTE_SFX_WIN := "res://local_res/slots/win.ogg"
const ROULETTE_SFX_VOLUME_DB := RSSlots.SLOTS_SFX_VOLUME_DB
const ROULETTE_MAX_AGE_S := RSSlots.SLOTS_MAX_AGE_S # 30 s, see RSSlots.slots_stale_reason
const ROULETTE_SEEN_CAP := 256 # spin_ids remembered for dedupe; oldest dropped first
const ROULETTE_TEXT_MAX := 24
# Timeline, in seconds from the start of a run (scaled by roulette_seconds_scale).
const ROULETTE_IN := 0.3 # slide + fade in from the right edge
const ROULETTE_SPIN := 4.0 # the wheel turns and eases out onto the pocket
const ROULETTE_TURNS := 5 # full turns before the landing
const ROULETTE_WIN_FLASH := 0.75
const ROULETTE_WIN_HOLD := 2.0
const ROULETTE_LOSE_HOLD := 1.6
const ROULETTE_OUT := 0.4

## Counters (read by tests/smoke_all.gd): runs started; pending spins replaced
## by a newer one; spins that never reached the queue (duplicate spin_id,
## stale, invalid, or widget off); payload fields that were clamped/corrected.
var roulette_runs := 0
var roulette_dropped := 0
var roulette_duplicates := 0
var roulette_stale := 0
var roulette_invalid := 0
var roulette_suppressed := 0
var roulette_spin_sfx_plays := 0
var roulette_win_sfx_plays := 0
## Tests only: every roulette duration is multiplied by this (> 0).
var roulette_seconds_scale := 1.0
## Tests only: the latest run's {spin_id, pocket (wanted), landed (pocket under
## the pointer when the wheel stopped), angle}.
var roulette_marks: Dictionary = {}
var _layer: CanvasLayer
var _sfx_loaded := false
var _spin_sfx: AudioStream
var _win_sfx: AudioStream
var _pending: Dictionary = {}
var _seen: Dictionary = {} # spin_id -> true, in insertion order


func start() -> void:
	if RS.nivek_relay and not RS.nivek_relay.roulette_spun.is_connected(on_roulette_spun):
		RS.nivek_relay.roulette_spun.connect(on_roulette_spun)
	_load_sfx.call_deferred()


func is_running() -> bool:
	return is_instance_valid(_layer) and not _layer.is_queued_for_deletion()


func is_queued() -> bool:
	return not _pending.is_empty()


func pending_spin_id() -> String:
	return str(_pending.get("spin_id", ""))


## Length of one run in seconds (before roulette_seconds_scale).
func run_seconds(win: bool) -> float:
	var hold := ROULETTE_WIN_FLASH + ROULETTE_WIN_HOLD if win else ROULETTE_LOSE_HOLD
	return ROULETTE_IN + ROULETTE_SPIN + hold + ROULETTE_OUT


## Relay kind "roulette" (RSNivekRelay.roulette_spun). Same steps as
## RSSlots.on_slots_spun: invalid -> roulette_invalid; spin_id seen ->
## roulette_duplicates; too old -> roulette_stale; widget off ->
## roulette_suppressed; else roulette_spin(). `ctx` is the relay context
## ({replay, ts, newest_ts}); {} = live without a server ts (always fresh).
func on_roulette_spun(payload: Dictionary, ctx: Dictionary = {}) -> void:
	var data := roulette_parse(payload)
	if data.is_empty():
		roulette_invalid += 1
		return
	var spin_id: String = data["spin_id"]
	if _seen.has(spin_id):
		roulette_duplicates += 1
		_log.i("Roulette: spin %s already seen, ignored" % spin_id)
		return
	_seen[spin_id] = true
	while _seen.size() > ROULETTE_SEEN_CAP:
		_seen.erase(_seen.keys()[0])
	var stale := RSSlots.slots_stale_reason(str(data["created_at"]), ctx, Time.get_unix_time_from_system())
	if not stale.is_empty():
		roulette_stale += 1
		_log.w("Roulette: spin %s %s (max %.0f s), not shown" % [spin_id, stale, ROULETTE_MAX_AGE_S])
		return
	if not RS.settings.roulette_widget_enabled:
		roulette_suppressed += 1
		_log.i("Roulette: widget turned off, spin %s not shown" % spin_id)
		return
	roulette_spin(data)


## Checks a raw relay payload against the nivek contract and returns a clean
## copy {spin_id, user, bet_type, bet_value, pocket, color, result, bet,
## payout, new_balance, unit_name, created_at}, or {} (logged) when it can't be
## shown: no spin_id, pocket not a whole number in 0..36, or result not
## "win"/"loss" ("lose" is read as "loss"). Everything else is clamped, never
## rejected: color always comes from the pocket (a mismatching one is logged),
## an unknown bet_type reads "", negative amounts read 0, text is cleaned and
## cut. Missing optional fields become "" or 0.
static func roulette_parse(payload: Dictionary) -> Dictionary:
	var spin_id := _str(payload, "spin_id")
	if spin_id.is_empty():
		_log.w("Roulette: payload without spin_id, ignored")
		return {}
	var pocket := _pocket(payload.get("pocket"))
	if pocket < 0:
		_log.w("Roulette: spin %s has pocket '%s' (want 0..36), ignored" % [spin_id, str(payload.get("pocket")).left(16)])
		return {}
	var result := _str(payload, "result").to_lower()
	if result == "lose":
		result = "loss"
	if result != "win" and result != "loss":
		_log.w("Roulette: spin %s has result '%s' (want win/loss), ignored" % [spin_id, result.left(16)])
		return {}
	var color := pocket_color(pocket)
	var sent_color := _str(payload, "color").to_lower()
	if not sent_color.is_empty() and sent_color != color:
		_log.w("Roulette: spin %s says pocket %d is %s; it is %s on the wheel, showing %s" % [
			spin_id, pocket, sent_color.left(16), color, color])
	var bet_type := _str(payload, "bet_type").to_lower()
	if not ROULETTE_BET_TYPES.has(bet_type):
		bet_type = ""
	return {
		"spin_id": spin_id,
		"user": RSSlots.slots_clean_text(_str(payload, "user"), ROULETTE_TEXT_MAX),
		"bet_type": bet_type,
		"bet_value": RSSlots.slots_clean_text(_str(payload, "bet_value"), 8),
		"pocket": pocket,
		"color": color,
		"result": result,
		"bet": maxi(_int(payload, "bet"), 0),
		"payout": maxi(_int(payload, "payout"), 0),
		"new_balance": _int(payload, "new_balance"),
		"unit_name": RSSlots.slots_clean_text(_str(payload, "unit_name"), ROULETTE_TEXT_MAX),
		"created_at": _str(payload, "created_at"),
	}


static func _str(d: Dictionary, key: String) -> String:
	var v: Variant = d.get(key)
	if v is String:
		var text: String = v
		return text.strip_edges()
	if v is int or v is float:
		return str(int(v))
	return ""


## JSON numbers arrive as floats; anything non-numeric counts as 0.
static func _int(d: Dictionary, key: String) -> int:
	var v: Variant = d.get(key)
	if v is int:
		return v
	if v is float:
		var f: float = v
		return int(clampf(f, -1.0e15, 1.0e15)) if is_finite(f) else 0
	if v is String:
		var text: String = v
		if text.strip_edges().is_valid_int():
			return text.strip_edges().to_int()
	return 0


## The pocket number in 0..36, or -1 when `v` isn't a whole number in range
## (a numeric string such as "17" is accepted).
static func _pocket(v: Variant) -> int:
	var n := -1
	if v is int:
		n = v
	elif v is float:
		var f: float = v
		if is_finite(f) and f == floorf(f) and absf(f) < 1000.0:
			n = int(f)
	elif v is String:
		var text: String = (v as String).strip_edges()
		if text.is_valid_int() and text.length() <= 3:
			n = text.to_int()
	return n if n >= 0 and n < ROULETTE_POCKETS else -1


## "green" for 0, else "red" or "black" by the standard European layout.
static func pocket_color(pocket: int) -> String:
	if pocket == 0:
		return "green"
	return "red" if ROULETTE_REDS.has(pocket) else "black"


static func color_of(color_name: String) -> Color:
	match color_name:
		"red": return ROULETTE_RED
		"green": return ROULETTE_GREEN
	return ROULETTE_BLACK


## Angle of one pocket's sector (radians).
static func sector_angle() -> float:
	return TAU / float(ROULETTE_POCKETS)


## Wheel angle (radians, clockwise) that puts `pocket` under the pointer (top)
## after at least `turns` full turns clockwise from `from_angle`. Deterministic:
## the same pocket always ends at the same angle modulo TAU, whatever the start.
static func target_angle(pocket: int, from_angle: float, turns: int = ROULETTE_TURNS) -> float:
	var idx := ROULETTE_ORDER.find(pocket)
	if idx < 0:
		idx = 0
	var rest := -float(idx) * sector_angle()
	return from_angle + float(maxi(turns, 0)) * TAU + fposmod(rest - from_angle, TAU)


## The pocket under the pointer for a wheel at `angle` (see target_angle).
static func pocket_at_pointer(angle: float) -> int:
	var idx := posmod(roundi(-angle / sector_angle()), ROULETTE_POCKETS)
	return ROULETTE_ORDER[idx]


## Layout for a viewport of size `vp`: {fit, panel: Rect2 on screen after the
## slide-in}. fit is 1 at 1080p and up, shrinks for smaller viewports so the
## panel keeps its place relative to the screen; the panel stays inside.
static func layout(vp: Vector2) -> Dictionary:
	var fit := 1.0
	if vp.x > 0.0:
		fit = minf(fit, vp.x / ROULETTE_REF.x)
	if vp.y > 0.0:
		fit = minf(fit, vp.y / ROULETTE_REF.y)
	var panel := Rect2(Vector2(vp.x - (ROULETTE_SIZE.x + ROULETTE_MARGIN) * fit, ROULETTE_TOP * fit), ROULETTE_SIZE * fit)
	return {"fit": fit, "panel": panel}


## "10 coins on red", "10 coins on 17", "on even", ... ("" for an unknown bet).
static func bet_text(bet_type: String, bet_value: String, bet: int, unit: String) -> String:
	var on := ""
	match bet_type:
		"straight":
			on = bet_value if not bet_value.is_empty() else "a number"
		"red", "black", "even", "odd":
			on = bet_type
	var amount := "%d %s" % [bet, unit] if bet > 0 else ""
	if on.is_empty():
		return amount
	return ("%s on %s" % [amount, on]).strip_edges()


## Toggle changed (config window): off hides a running wheel at once and drops
## the waiting spin.
func apply_settings() -> void:
	if RS.settings.roulette_widget_enabled:
		return
	_pending = {}
	if is_instance_valid(_layer):
		_finish(_layer)


## Queue of one, as RSSlots.slots_spin: a spin during a run waits; a newer one
## replaces the waiting one (roulette_dropped). Only the animation is lost.
func roulette_spin(data: Dictionary) -> void:
	if is_running():
		if is_queued():
			roulette_dropped += 1
			_log.i("Roulette: spin %s replaced in the queue by spin %s" % [pending_spin_id(), data["spin_id"]])
		_pending = data
		return
	if is_queued():
		roulette_dropped += 1
		_pending = {}
	_start(data)


## One run: a CanvasLayer (group ROULETTE_GROUP, metas roulette_spin_id /
## roulette_pocket / roulette_result) holding the panel. Every tween belongs to
## the layer, so freeing it stops everything; the last step frees it and starts
## the pending spin. Controls ignore the mouse and none joins "UI".
func _start(data: Dictionary) -> void:
	roulette_runs += 1
	_load_sfx()
	var k := roulette_seconds_scale if roulette_seconds_scale > 0.0 else 1.0
	var spin_id: String = data["spin_id"]
	var pocket: int = data["pocket"]
	var color: String = data["color"]
	var win: bool = data["result"] == "win"
	var who: String = data["user"]
	if who.is_empty():
		who = "Someone"
	var unit: String = data["unit_name"]
	if unit.is_empty():
		unit = "coins"
	roulette_marks = {"spin_id": spin_id, "pocket": pocket}

	var layer := RSOnScreen.make_layer(ROULETTE_LAYER, "RouletteLayer")
	layer.add_to_group(ROULETTE_GROUP)
	layer.set_meta("roulette_spin_id", spin_id)
	layer.set_meta("roulette_pocket", pocket)
	layer.set_meta("roulette_result", data["result"])
	add_child(layer)
	_layer = layer

	var vp := get_viewport().get_visible_rect().size
	var lay := layout(vp)
	var fit: float = lay["fit"]
	var shown: Rect2 = lay["panel"]

	var root := Panel.new()
	root.name = "Roulette"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.size = ROULETTE_SIZE
	root.scale = Vector2(fit, fit)
	root.position = Vector2(vp.x + 4.0, shown.position.y)
	root.modulate.a = 0.0
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.05, 0.08, 0.78)
	style.set_corner_radius_all(24)
	style.set_border_width_all(5)
	style.border_color = Color(1.0, 1.0, 1.0, 0.18)
	root.add_theme_stylebox_override("panel", style)
	layer.add_child(root)

	var text_w := ROULETTE_SIZE.x - 2.0 * ROULETTE_PAD
	var lb_name := _label("lb_roulette_name", who, ROULETTE_FONT_NAME, Color.WHITE)
	lb_name.position = Vector2(ROULETTE_PAD, 6.0)
	lb_name.size = Vector2(text_w, 40.0)
	root.add_child(lb_name)
	var lb_bet := _label("lb_roulette_bet", bet_text(data["bet_type"], data["bet_value"], data["bet"], unit),
		ROULETTE_FONT_BET, Color(0.85, 0.85, 0.9))
	lb_bet.position = Vector2(ROULETTE_PAD, 44.0)
	lb_bet.size = Vector2(text_w, 32.0)
	root.add_child(lb_bet)

	var wheel := RouletteWheel.new()
	wheel.name = "wheel"
	wheel.size = Vector2(ROULETTE_WHEEL_D, ROULETTE_WHEEL_D)
	wheel.position = Vector2((ROULETTE_SIZE.x - ROULETTE_WHEEL_D) / 2.0, ROULETTE_WHEEL_Y)
	root.add_child(wheel)

	var result_y := ROULETTE_WHEEL_Y + ROULETTE_WHEEL_D + 6.0
	var lb_result := _label("lb_roulette_result", "%d %s" % [pocket, color.to_upper()],
		ROULETTE_FONT_RESULT, _text_color(color))
	lb_result.position = Vector2(ROULETTE_PAD, result_y)
	lb_result.size = Vector2(text_w, 38.0)
	lb_result.modulate.a = 0.0
	root.add_child(lb_result)
	var amount := ""
	if win:
		amount = RSSlots.slots_amount_text(data["payout"], unit)
	elif data["bet"] > 0:
		amount = "-%d %s" % [data["bet"], unit]
	var lb_amount := _label("lb_roulette_amount", amount, ROULETTE_FONT_NAME,
		ROULETTE_GOLD if win else Color(0.78, 0.78, 0.82))
	lb_amount.position = Vector2(ROULETTE_PAD, result_y + 38.0)
	lb_amount.size = Vector2(text_w, 36.0)
	lb_amount.modulate.a = 0.0
	root.add_child(lb_amount)

	var sfx_spin := RSSfx.make_player("sfx_roulette_spin", _spin_sfx, ROULETTE_SFX_VOLUME_DB)
	layer.add_child(sfx_spin)
	var sfx_win: AudioStreamPlayer = null
	if win:
		sfx_win = RSSfx.make_player("sfx_roulette_win", _win_sfx, ROULETTE_SFX_VOLUME_DB)
		layer.add_child(sfx_win)

	var tw := layer.create_tween()
	tw.tween_property(root, "position:x", shown.position.x, ROULETTE_IN * k) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.parallel().tween_property(root, "modulate:a", 1.0, ROULETTE_IN * k)
	tw.tween_callback(_spin_sfx_start.bind(sfx_spin))
	# Fast at first, easing out onto the server's pocket. tween_property ends on
	# exactly the final value, so the landing doesn't depend on frame timing.
	tw.tween_property(wheel, "angle", target_angle(pocket, wheel.angle), ROULETTE_SPIN * k) \
		.set_trans(Tween.TRANS_QUART).set_ease(Tween.EASE_OUT)
	tw.tween_callback(_reveal.bind(wheel, spin_id, sfx_spin, sfx_win))
	tw.tween_property(lb_result, "modulate:a", 1.0, 0.2 * k)
	tw.parallel().tween_property(lb_amount, "modulate:a", 1.0, 0.2 * k)
	if win:
		var step := ROULETTE_WIN_FLASH / 6.0 * k
		for _p in 3:
			tw.tween_property(wheel, "highlight", 1.0, step)
			tw.parallel().tween_property(lb_amount, "modulate", Color(1.4, 1.3, 0.8), step)
			tw.tween_property(wheel, "highlight", 0.4, step)
			tw.parallel().tween_property(lb_amount, "modulate", Color.WHITE, step)
		tw.tween_interval(maxf(ROULETTE_WIN_HOLD - 0.2, 0.0) * k)
	else:
		tw.tween_property(wheel, "highlight", 0.6, 0.2 * k)
		tw.tween_interval(maxf(ROULETTE_LOSE_HOLD - 0.4, 0.0) * k)
	tw.tween_property(root, "modulate:a", 0.0, ROULETTE_OUT * k)
	tw.tween_callback(_finish.bind(layer))
	_log.i("Roulette: run %d, spin %s: %s on %s, pocket %d %s, %s (bet %d, payout %d)" % [
		roulette_runs, spin_id, who, data["bet_type"], pocket, color, data["result"], data["bet"], data["payout"]])


func _spin_sfx_start(sfx_spin: AudioStreamPlayer) -> void:
	roulette_spin_sfx_plays += 1
	RSSfx.play(sfx_spin)


## The wheel has stopped (tween callback): record what is under the pointer,
## light the pocket, cut the spin sound and play the jingle on a win.
func _reveal(wheel: RouletteWheel, spin_id: String, sfx_spin: AudioStreamPlayer, sfx_win: AudioStreamPlayer) -> void:
	if str(roulette_marks.get("spin_id", "")) == spin_id:
		roulette_marks["landed"] = pocket_at_pointer(wheel.angle)
		roulette_marks["angle"] = wheel.angle
	wheel.landed = true
	sfx_spin.stop()
	if sfx_win != null:
		roulette_win_sfx_plays += 1
		RSSfx.play(sfx_win)


func _finish(layer: CanvasLayer) -> void:
	if is_instance_valid(layer):
		for n: Node in layer.find_children("*", "AudioStreamPlayer", false, false):
			(n as AudioStreamPlayer).stop()
		layer.queue_free()
	if _layer == layer:
		_layer = null
	if is_queued():
		var next: Dictionary = _pending
		_pending = {}
		_start(next)


static func _text_color(color: String) -> Color:
	match color:
		"red": return Color("ff4d5e")
		"green": return Color("3ddc84")
	return Color.WHITE


func _label(node_name: String, text: String, font_size: int, color: Color) -> Label:
	var lb := RSOnScreen.make_outlined_label(node_name, text, font_size, color, Color.BLACK,
		ROULETTE_OUTLINE, HORIZONTAL_ALIGNMENT_CENTER, TextServer.OVERRUN_TRIM_ELLIPSIS)
	lb.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lb.clip_text = true
	return lb


## Loads the sounds once; a missing one is retried on the next run and the run
## plays without it.
func _load_sfx() -> void:
	if _sfx_loaded:
		return
	if _spin_sfx == null:
		_spin_sfx = RSSfx.load_stream(ROULETTE_SFX_SPIN)
		if _spin_sfx == null:
			_log.w("Roulette: could not load %s, playing without it" % ROULETTE_SFX_SPIN)
	if _win_sfx == null:
		_win_sfx = RSSfx.load_stream(ROULETTE_SFX_WIN)
		if _win_sfx == null:
			_log.w("Roulette: could not load %s, playing without it" % ROULETTE_SFX_WIN)
	_sfx_loaded = _spin_sfx != null and _win_sfx != null


## The wheel: 37 sectors in ROULETTE_ORDER, clockwise, pocket ROULETTE_ORDER[i]
## centered at angle i * sector_angle() + `angle` from the top; a fixed gold
## pointer at the top. Drawn from primitives and the fallback font only.
class RouletteWheel extends Control:
	var angle := 0.0:
		set(v):
			angle = v
			queue_redraw()
	## 0..1, how strongly the pocket under the pointer is lit (after landing).
	var highlight := 0.0:
		set(v):
			highlight = v
			queue_redraw()
	var landed := false:
		set(v):
			landed = v
			queue_redraw()

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE

	func _draw() -> void:
		var c := size / 2.0
		var r := minf(size.x, size.y) / 2.0 - 4.0
		var r_in := r * 0.62
		var step := RSRoulette.sector_angle()
		var font: Font = ThemeDB.fallback_font
		var fs := maxi(8, int(r * 0.085))
		draw_circle(c, r + 3.0, Color("6b4a1f")) # wooden rim
		var under := RSRoulette.pocket_at_pointer(angle)
		for i in RSRoulette.ROULETTE_POCKETS:
			var pocket: int = RSRoulette.ROULETTE_ORDER[i]
			# Godot angles: 0 = +x, clockwise (y down); the pointer is at -PI/2.
			var mid := -PI / 2.0 + float(i) * step + angle
			var a0 := mid - step / 2.0
			var a1 := mid + step / 2.0
			var pts := PackedVector2Array()
			for j in 5:
				var a := lerpf(a0, a1, float(j) / 4.0)
				pts.append(c + Vector2(cos(a), sin(a)) * r)
			for j in 5:
				var a := lerpf(a1, a0, float(j) / 4.0)
				pts.append(c + Vector2(cos(a), sin(a)) * r_in)
			var col := RSRoulette.color_of(RSRoulette.pocket_color(pocket))
			if landed and pocket == under:
				col = col.lerp(RSRoulette.ROULETTE_GOLD, 0.55 * highlight)
			draw_colored_polygon(pts, col)
			draw_line(c + Vector2(cos(a0), sin(a0)) * r_in, c + Vector2(cos(a0), sin(a0)) * r,
				Color(0.85, 0.75, 0.45, 0.6), 1.0, true)
			if font != null:
				var txt := str(pocket)
				var tp := c + Vector2(cos(mid), sin(mid)) * (r * 0.83)
				var w := font.get_string_size(txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
				draw_set_transform(tp, mid + PI / 2.0, Vector2.ONE)
				draw_string(font, Vector2(-w / 2.0, fs * 0.35), txt, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, Color.WHITE)
				draw_set_transform(Vector2.ZERO, 0.0, Vector2.ONE)
		# Hub: cone, spokes turning with the wheel, cap.
		draw_circle(c, r_in, Color("3a2a14"))
		draw_circle(c, r_in * 0.9, Color("8a6a35"))
		for s in 4:
			var a := angle + float(s) * PI / 2.0
			draw_line(c - Vector2(cos(a), sin(a)) * r_in * 0.6, c + Vector2(cos(a), sin(a)) * r_in * 0.6,
				Color("d9b866"), maxf(2.0, r * 0.03), true)
		draw_circle(c, r_in * 0.18, Color("e8cf86"))
		# Pointer: a gold wedge at the top, pointing down into the pocket ring.
		var tip := c + Vector2(0.0, -r * 0.86)
		var ptr := PackedVector2Array([tip, c + Vector2(-r * 0.09, -r - 10.0), c + Vector2(r * 0.09, -r - 10.0)])
		draw_colored_polygon(ptr, RSRoulette.ROULETTE_GOLD)
		draw_polyline(PackedVector2Array([ptr[0], ptr[1], ptr[2], ptr[0]]), Color.BLACK, 2.0, true)
