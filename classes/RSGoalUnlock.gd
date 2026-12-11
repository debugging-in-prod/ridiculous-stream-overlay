extends Node
class_name RSGoalUnlock
## Group goal unlock effects and thank-you (Feature B5). Created in code under
## Modules by RSMain.start_everything (RS.goal_unlock), like RSThanks and
## RSGoalBar, and started after RSGoalBar.
##
## Listens to RSGoalBar.unlock_moment, which plays once per goal id and only
## for a live goal_unlocked that is not stale, while the bar is on and shows
## the goal (so a replayed or old unlock never gets here). Per unlock, at most
## once per goal id (its own SeenIds on top of RSGoalBar's guard):
## - the effect for the goal's effect_key, through this module's RSEffects table
##   (effects): "chaos" -> KEY_CHAOS ("Chaos mode"); any other key, or none ->
##   KEY_CELEBRATION (short snow, never a crash; the key is logged). The table's
##   gate is RSSettings.goal_unlock_effects_enabled (off -> nothing runs).
## - a thank-you banner through RSThanks.credit_goal (top contributor from
##   nivek's optional top_contributor, else "Goal unlocked: <title>!"), when
##   RSSettings.goal_unlock_thanks_enabled and thanks_enabled are on.
## Nothing here posts to Twitch chat or plays a sound of its own.
##
## Both entries run one at a time through their own RSEffects.Queue
## ("goal_unlock"), each awaited to its end; the queue's watchdog calls
## stop_now() on a run that hangs. Chaos mode is a timed bundle of existing
## effects over chaos_s() (CHAOS_S, 16 s):
##   0 %   speed lines (speed_lines.gdshader, material built in code, click-through layer)
##         and the snow shader (RS.manadono_snow; let_it_snow is not used, it
##         posts to chat), both until the end; CHAOS_BEANS fake beans
##         (RSCustom.spawn_fake_beans), cut to the room left under
##         RSPhysicsScene.SHARD_BODIES_CAP
##   15 %  zero-G (RSCustom.zero_g) for ZERO_G_SHARE of the bundle; gravity
##         ramps back over the scene's own 5 s, so it is back about at the end
##   30 / 55 / 80 %  shake (RSCustom.shake_bodies)
## Physics steps are skipped (logged, last_skipped) while a nuke runs, while
## the physics scene is closing, or without one. Snow already on (!snow) is left
## alone and not hidden at the end.

static var _log: TwitchLogger = TwitchLogger.new(&"RSGoalUnlock")

## A bundle (KEY_CHAOS or KEY_CELEBRATION) played to its end (not emitted for
## one stopped early by stop_now).
signal effect_finished(key: String)

const KEY_CHAOS := "chaos"
const KEY_CELEBRATION := "celebration"
const LABEL_CHAOS := "Chaos mode"
const LABEL_CELEBRATION := "Goal celebration"
## The effects table's gate: a bool on RS.settings (see RSEffects.gate_open).
const GATE := &"goal_unlock_effects_enabled"

const CHAOS_S := 16.0
const CELEBRATION_S := 5.0
const CHAOS_BEANS := 69
## Share of the bundle zero-G lasts (before the scene's 5 s gravity ramp).
const ZERO_G_SHARE := 0.55

const STEP_SPEED_LINES := "speed_lines"
const STEP_SNOW := "snow"
const STEP_BEANS := "beans"
const STEP_ZERO_G := "zero_g"
const STEP_SHAKE := "shake"
## [share of chaos_s(), step], in order.
const CHAOS_PLAN: Array = [
	[0.0, STEP_SPEED_LINES], [0.0, STEP_SNOW], [0.0, STEP_BEANS],
	[0.15, STEP_ZERO_G], [0.3, STEP_SHAKE], [0.55, STEP_SHAKE], [0.8, STEP_SHAKE],
]

## The speed lines material is built in code: shaders/speed_lines.material has
## no noise texture and no line_color, which renders an opaque black vignette.
const SPEED_LINES_SHADER := "res://shaders/speed_lines.gdshader"
## Tuned by rendering (GL Compatibility): white semi-transparent lines only near
## the screen edges; the centre stays clear so the streamer's game stays visible.
const SPEED_LINES_COLOR := Color(1, 1, 1, 0.55)
const SPEED_LINES_COUNT := 1.5
const SPEED_LINES_DENSITY := 0.45
const SPEED_LINES_FALLOFF := 0.15
const SPEED_LINES_MASK_SIZE := 0.25
const SPEED_LINES_MASK_EDGE := 0.7
const SPEED_LINES_ANIM_SPEED := 10.0
## Noise texture the lines are cut from (built-in NoiseTexture2D, no asset).
const SPEED_LINES_NOISE_SIZE := 512
const SPEED_LINES_NOISE_FREQ := 0.08
const GOAL_UNLOCK_GROUP := &"rs_goal_unlock"
# Below the goal bar (99) and every transient effect, so the HUD stays readable.
const SPEED_LINES_LAYER := 98
const SPEED_LINES_FADE_S := 0.3

## Queue: at most this many bundles WAIT (two goals unlocking back to back);
## a waiting one older than MAX_AGE_S is skipped (cosmetic, a moment).
const QUEUE_CAP := 2
const QUEUE_GAP_S := 0.5
const MAX_AGE_S := 30.0
## Watchdog = the bundle's length plus this.
const WATCHDOG_MARGIN_S := 5.0
## Goal ids remembered for the once-per-goal guard.
const SEEN_CAP := 64

var effects: RSEffects
var queue := RSEffects.Queue.new("goal_unlock", QUEUE_CAP, QUEUE_GAP_S)
var seen := RSEffects.SeenIds.new(SEEN_CAP)

## Tests only: scales CHAOS_S and CELEBRATION_S (> 0).
var seconds_scale := 1.0
## Tests only: > 0 replaces CHAOS_BEANS.
var beans_override := 0

## Unlocks handled, duplicate unlocks ignored (same goal id), bundles accepted
## by RSEffects.run, unlocks with the effects off, unknown / empty keys (played
## as KEY_CELEBRATION), bundles started, thank-you banners queued, and banners
## not asked for (goal_unlock_thanks_enabled off).
var unlocks := 0
var duplicates := 0
var accepted := 0
var suppressed := 0
var unknown_keys := 0
var chaos_runs := 0
var celebrations := 0
var thanks_credited := 0
var thanks_suppressed := 0
## Steps the last bundle started / skipped ("<step>: <reason>").
var last_steps := PackedStringArray()
var last_skipped := PackedStringArray()

var _gen := 0
var _speed_layer: CanvasLayer
## Built once by _speed_lines_material(), then reused.
var _speed_mat: ShaderMaterial
var _speed_noise: NoiseTexture2D
# The snow was turned on by a bundle (so the bundle turns it off again).
var _snow_owned := false


func _init() -> void:
	_build_effects()


func start() -> void:
	if RS.goal_bar:
		RS.goal_bar.unlock_moment.connect(on_unlock_moment)
	_log.i("Started (effects=%s thanks=%s chaos %.1f s)" % [
		RS.settings.goal_unlock_effects_enabled, RS.settings.goal_unlock_thanks_enabled, chaos_s()])


func _build_effects() -> void:
	var t := RSEffects.new(GATE)
	t.add(KEY_CHAOS, func(_u, _d): await _chaos(), false, null, LABEL_CHAOS)
	t.add(KEY_CELEBRATION, func(_u, _d): await _celebrate(), false, null, LABEL_CELEBRATION)
	for k: String in t.keys():
		t.use_queue(k, queue, MAX_AGE_S)
		t.set_abort(k, stop_now)
	effects = t


#region Public API
## RSGoalBar.unlock_moment: the goal is RS.goal_bar's stored one (the unlocked
## frame; this runs synchronously inside RSGoalBar.on_goal_unlocked).
func on_unlock_moment(effect_key: String) -> void:
	var goal: Dictionary = RS.goal_bar.current_goal() if RS.goal_bar else {}
	var id := int(goal.get("id", 0))
	if seen.check_and_record(str(id)):
		duplicates += 1
		_log.i("Goal %d: unlock already handled, nothing runs again" % id)
		return
	unlocks += 1
	play(effect_key)
	var top: Dictionary = {}
	if goal.get("top_contributor") is Dictionary:
		top = goal["top_contributor"]
	thank(str(goal.get("title", "")), top)


## Runs the bundle for effect_key (resolve_key) through the effects table, if
## goal_unlock_effects_enabled. Also the screenshot helper (no once-per-goal
## guard here). True if RSEffects.run accepted it (started or queued).
func play(effect_key: String) -> bool:
	var key := resolve_key(effect_key)
	if key != KEY_CHAOS:
		unknown_keys += 1
		_log.i("Goal unlock effect_key '%s' unknown or empty: generic celebration" % effect_key)
	var e: RSEffects.Entry = effects.find(key)
	if not RSEffects.gate_open(effects.gate_for(key)):
		suppressed += 1
		_log.i("Goal unlock effect '%s' not run: %s is off" % [e.label, GATE])
		return false
	queue.watchdog_s = maxf(chaos_s(), celebration_s()) + WATCHDOG_MARGIN_S
	var d := RSTwitchEventData.new()
	d.display_name = "goal unlock"
	if not RSEffects.accepted(RSEffects.run(e, null, d)):
		return false
	accepted += 1
	return true


## The thank-you banner (RSThanks.credit_goal), if goal_unlock_thanks_enabled.
## top = {name, bits, anonymous} or {} (none).
func thank(title: String, top: Dictionary) -> bool:
	if not RS.settings.goal_unlock_thanks_enabled:
		thanks_suppressed += 1
		_log.i("Goal unlock thanks not shown: goal_unlock_thanks_enabled is off")
		return false
	if not RS.thanks or not RS.thanks.credit_goal(title, top):
		return false
	thanks_credited += 1
	return true


## KEY_CHAOS for "chaos" (case and spaces ignored), else KEY_CELEBRATION.
static func resolve_key(effect_key: String) -> String:
	return KEY_CHAOS if effect_key.strip_edges().to_lower() == KEY_CHAOS else KEY_CELEBRATION


func chaos_s() -> float:
	return CHAOS_S * _scale()


func celebration_s() -> float:
	return CELEBRATION_S * _scale()


## True while a bundle plays, sits out its gap, or one is waiting.
func is_busy() -> bool:
	return queue.is_busy()


func is_speed_lines_showing() -> bool:
	return is_instance_valid(_speed_layer) and not _speed_layer.is_queued_for_deletion()


## The speed lines ColorRect while it shows, else null (smoke test hook).
func speed_lines_rect() -> ColorRect:
	if not is_speed_lines_showing():
		return null
	return _speed_layer.get_node_or_null("speed_lines") as ColorRect


## Stops what a bundle left on screen (speed lines, its snow) and makes a
## running bundle's coroutine return quietly. Also the queue's abort hook.
## Zero-G already started finishes on its own schedule.
func stop_now() -> void:
	_gen += 1
	_end_visuals()


## Why physics steps can't run now ("" = they can).
static func physics_block_reason() -> String:
	var ps: RSPhysicsScene = RS.physic_scene
	if not is_instance_valid(ps):
		return "no physics scene"
	if ps.is_nuking:
		return "nuke running"
	if ps.is_closing:
		return "physics scene closing"
	return ""
#endregion


#region Bundles
func _scale() -> float:
	return seconds_scale if seconds_scale > 0.0 else 1.0


# Awaited by the queue: returns at the end of the bundle (or early, quietly,
# after stop_now).
func _chaos() -> void:
	stop_now()
	var gen := _gen
	chaos_runs += 1
	last_steps = PackedStringArray()
	last_skipped = PackedStringArray()
	var total := chaos_s()
	var t0 := Time.get_ticks_msec()
	_log.i("Chaos mode for %.1f s" % total)
	for step: Array in CHAOS_PLAN:
		var wait_s: float = float(step[0]) * total - float(Time.get_ticks_msec() - t0) / 1000.0
		if wait_s > 0.0:
			await get_tree().create_timer(wait_s).timeout
			if gen != _gen:
				return
		_chaos_step(str(step[1]), total)
	var left_s: float = total - float(Time.get_ticks_msec() - t0) / 1000.0
	if left_s > 0.0:
		await get_tree().create_timer(left_s).timeout
		if gen != _gen:
			return
	_end_visuals()
	_log.i("Chaos mode over (steps %s, skipped %s)" % [last_steps, last_skipped])
	effect_finished.emit(KEY_CHAOS)


func _chaos_step(step: String, total: float) -> void:
	if step == STEP_SPEED_LINES:
		if _show_speed_lines():
			last_steps.append(step)
		else:
			_skip(step, "material missing")
		return
	if step == STEP_SNOW:
		var why := _show_snow()
		if why.is_empty():
			last_steps.append(step)
		else:
			_skip(step, why)
		return
	var reason := physics_block_reason()
	if not reason.is_empty():
		_skip(step, reason)
		return
	var ps: RSPhysicsScene = RS.physic_scene
	if step == STEP_BEANS:
		var n: int = mini(beans_override if beans_override > 0 else CHAOS_BEANS, ps.SHARD_BODIES_CAP - ps.obj_count)
		if n <= 0:
			_skip(step, "body cap %d reached" % ps.SHARD_BODIES_CAP)
			return
		# Coroutines, not awaited: they run alongside the bundle.
		RS.custom.spawn_fake_beans("", null, PackedStringArray([str(n)]))
	elif step == STEP_ZERO_G:
		RS.custom.zero_g("", null, PackedStringArray(["%.2f" % maxf(total * ZERO_G_SHARE, 1.0)]))
	elif step == STEP_SHAKE:
		RS.custom.shake_bodies()
	last_steps.append(step)


func _skip(step: String, reason: String) -> void:
	last_skipped.append("%s: %s" % [step, reason])
	_log.i("Goal unlock step '%s' skipped: %s" % [step, reason])


# Generic celebration: the snow shader for celebration_s().
func _celebrate() -> void:
	stop_now()
	var gen := _gen
	celebrations += 1
	last_steps = PackedStringArray()
	last_skipped = PackedStringArray()
	var why := _show_snow()
	if why.is_empty():
		last_steps.append(STEP_SNOW)
	else:
		_skip(STEP_SNOW, why)
	await get_tree().create_timer(celebration_s()).timeout
	if gen != _gen:
		return
	_end_visuals()
	effect_finished.emit(KEY_CELEBRATION)


# "" when the snow is now on (and owned by this bundle), else why not.
func _show_snow() -> String:
	var snow: ColorRect = RS.manadono_snow
	if not is_instance_valid(snow):
		return "no snow node"
	if snow.visible:
		return "already snowing"
	snow.show()
	_snow_owned = true
	return ""


func _show_speed_lines() -> bool:
	if is_speed_lines_showing():
		return true
	var mat := _speed_lines_material()
	if mat == null:
		return false
	var layer := RSOnScreen.make_layer(SPEED_LINES_LAYER, "GoalUnlockSpeedLines")
	layer.add_to_group(GOAL_UNLOCK_GROUP)
	var rect := ColorRect.new()
	rect.name = "speed_lines"
	# ColorRect defaults to MOUSE_FILTER_STOP: keep the overlay click-through.
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.material = mat
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	layer.add_child(rect)
	add_child(layer)
	_speed_layer = layer
	# Hidden until the noise texture exists: a texture-less shader draws black.
	rect.visible = false
	rect.modulate.a = 0.0
	_fade_in_speed_lines(rect) # not awaited: never blocks the bundle
	return true


## Builds (once) the speed lines ShaderMaterial with its own noise texture.
func _speed_lines_material() -> ShaderMaterial:
	if _speed_mat != null:
		return _speed_mat
	if not ResourceLoader.exists(SPEED_LINES_SHADER):
		return null
	var shader := load(SPEED_LINES_SHADER) as Shader
	if shader == null:
		return null
	var fnl := FastNoiseLite.new()
	fnl.noise_type = FastNoiseLite.TYPE_SIMPLEX
	fnl.frequency = SPEED_LINES_NOISE_FREQ
	var tex := NoiseTexture2D.new()
	tex.width = SPEED_LINES_NOISE_SIZE
	tex.height = SPEED_LINES_NOISE_SIZE
	tex.seamless = true
	tex.noise = fnl # generated asynchronously; see _fade_in_speed_lines
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("noise", tex)
	mat.set_shader_parameter("line_color", SPEED_LINES_COLOR)
	mat.set_shader_parameter("line_count", SPEED_LINES_COUNT)
	mat.set_shader_parameter("line_density", SPEED_LINES_DENSITY)
	mat.set_shader_parameter("line_faloff", SPEED_LINES_FALLOFF) # shader's spelling
	mat.set_shader_parameter("mask_size", SPEED_LINES_MASK_SIZE)
	mat.set_shader_parameter("mask_edge", SPEED_LINES_MASK_EDGE)
	mat.set_shader_parameter("animation_speed", SPEED_LINES_ANIM_SPEED)
	_speed_noise = tex
	_speed_mat = mat
	return mat


## Shows and fades the rect in once the noise texture has generated. Stays
## hidden (never black) if the layer is gone before that.
func _fade_in_speed_lines(rect: ColorRect) -> void:
	while _speed_noise != null and _speed_noise.get_image() == null:
		await _speed_noise.changed
		if not is_instance_valid(rect) or rect.is_queued_for_deletion():
			return
	if not is_instance_valid(rect) or rect.is_queued_for_deletion() or not rect.is_inside_tree():
		return
	rect.visible = true
	rect.create_tween().tween_property(rect, "modulate:a", 1.0, SPEED_LINES_FADE_S)


func _end_visuals() -> void:
	if is_instance_valid(_speed_layer):
		_speed_layer.queue_free()
	_speed_layer = null
	if _snow_owned:
		_snow_owned = false
		var snow: ColorRect = RS.manadono_snow
		if is_instance_valid(snow):
			snow.hide()
#endregion
