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
## effects over chaos_s() (CHAOS_S, 16 s), CHAOS_PLAN:
##   0 %   speed lines (speed_lines.gdshader, material built in code, click-through
##         layer; dense and fast, the noise-cut lines stay semi-transparent and
##         the very center stays clear) and the snow shader (RS.manadono_snow,
##         made denser and faster with SNOW_BOOST, restored at the end;
##         let_it_snow is not used, it posts to chat), both until the end
##   0-32 %  CHAOS_BEANS fake beans (RSCustom.fake_beans_param, the cans of
##         spawn_fake_beans) in bean_waves() waves of at most WAVE_MAX, one every
##         4 % (0.64 s), one bean per BEAN_GAP_S per wave. The total is cut to the
##         room left under RSPhysicsScene.SHARD_BODIES_CAP when the first wave
##         runs, and no bean is added once obj_count reaches the cap
##   10-90 %  a shake every 10 % (SHAKE_PULSES impulses of SHAKE_IMPULSE, 2.5x
##         the !shake command's)
##   15 %  zero-G (RSCustom.zero_g) until ZERO_G_END; 50 % a second zero-G pulse
##         (two more kicks) whose gravity ramp lines up with the first, so gravity
##         ramps back over the scene's own 5 s from ZERO_G_END (about the end)
##   45 %  the physics scene's bottom fire (start_bottom_fire, the nuke's flames)
##         for FIRE_SHARE of the bundle
## Physics steps (beans, shakes, zero-G, fire) are skipped (logged, last_skipped)
## while a nuke runs, while the physics scene is closing, or without one. Bean
## waves and shake pulses already running stop on the same conditions; the
## bundle's fire stops too (during a nuke it is left to the nuke's own fire).
## Snow already on (!snow) is left alone: not boosted, not hidden at the end.
##
## End cleanup: when the chaos bundle plays to its end, stop_now() clears its
## visuals (as above) and clear_chaos_bodies() then frees every bean chaos mode
## spawned (tagged CHAOS_BODY_GROUP) through RSPhysicsScene.clear_bodies, the
## clearing part of the !nuke command (RSPhysicsScene.nuke) without its sounds,
## fire or is_nuking lockout, so a chaos run queued right behind is never
## blocked. Only chaos beans go: beans, names, grenades and the laser that were
## on screen before (or spawned during) chaos mode stay. Repeated chaos runs
## don't pile up beans. Gravity is not touched: zero-G finishes on its own ramp.
## stop_now() alone (watchdog, queue abort) does not free beans; beans an
## aborted run left keep the tag and go at the next chaos run's end. The
## generic celebration spawns no bodies and frees none.

static var _log: RSLog = RSLog.new(&"RSGoalUnlock")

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
## Total fake beans across the waves. Measured (tests/run_chaos_bench.sh, Linux,
## llvmpipe, speed lines + snow + zero-G + shake): frame time collapses between
## 1200 and 1600 beans; this is about 70 % of 1200.
const CHAOS_BEANS := 840
## Most beans one wave spawns (RSCustom.spawn_fake_beans' own limit for a count).
const WAVE_MAX := 100
## Real seconds between two beans of one wave (as spawn_fake_beans; not scaled).
const BEAN_GAP_S := 0.03
## Zero-G steps last until this share of the bundle (then the scene's 5 s ramp).
const ZERO_G_END := 0.7
## One shake: SHAKE_PULSES impulses of SHAKE_IMPULSE, SHAKE_GAP_S apart (the
## !shake command is 10 impulses of 100, 0.05 s apart).
const SHAKE_PULSES := 10
const SHAKE_IMPULSE := 250.0
const SHAKE_GAP_S := 0.05
## The bottom fire's hold, as a share of the bundle (plus its 0.6 s in and out).
const FIRE_SHARE := 0.25
const FIRE_MIN_S := 0.5

const STEP_SPEED_LINES := "speed_lines"
const STEP_SNOW := "snow"
const STEP_BEANS := "beans"
const STEP_ZERO_G := "zero_g"
const STEP_SHAKE := "shake"
const STEP_FIRE := "fire"
## [share of chaos_s(), step], in order. Every STEP_BEANS entry is one wave.
const CHAOS_PLAN: Array = [
	[0.0, STEP_SPEED_LINES], [0.0, STEP_SNOW], [0.0, STEP_BEANS],
	[0.04, STEP_BEANS], [0.08, STEP_BEANS], [0.1, STEP_SHAKE], [0.12, STEP_BEANS],
	[0.15, STEP_ZERO_G], [0.16, STEP_BEANS], [0.2, STEP_BEANS], [0.2, STEP_SHAKE],
	[0.24, STEP_BEANS], [0.28, STEP_BEANS], [0.3, STEP_SHAKE], [0.32, STEP_BEANS],
	[0.4, STEP_SHAKE], [0.45, STEP_FIRE], [0.5, STEP_ZERO_G], [0.5, STEP_SHAKE],
	[0.6, STEP_SHAKE], [0.7, STEP_SHAKE], [0.8, STEP_SHAKE], [0.9, STEP_SHAKE],
]

## Snow shader parameters chaos mode sets while it owns the snow (restored at
## the end). rows / columns keep the material's 4:1 ratio, so flakes keep shape.
const SNOW_BOOST := {
	"rows": 32.0, "columns": 8.0, "vertical_scroll": 0.35,
	"horizontal_scroll": 0.06, "wave_speed": 1.0,
}

## The speed lines material is built in code: shaders/speed_lines.material has
## no noise texture and no line_color, which renders an opaque black vignette.
const SPEED_LINES_SHADER := "res://shaders/speed_lines.gdshader"
## Chaos tuning (GL Compatibility): white semi-transparent lines cut from the
## noise, more spokes reaching further in and jumping faster; only the center
## (mask_size) stays clear. Before the chaos intensity pass it was alpha 0.55,
## count 1.5, density 0.45, falloff 0.15, mask 0.25 / 0.7, speed 10 (lines near
## the edges only, tuned by rendering).
const SPEED_LINES_COLOR := Color(1, 1, 1, 0.7)
const SPEED_LINES_COUNT := 2.0
const SPEED_LINES_DENSITY := 0.75
const SPEED_LINES_FALLOFF := 0.2
const SPEED_LINES_MASK_SIZE := 0.15
const SPEED_LINES_MASK_EDGE := 0.6
const SPEED_LINES_ANIM_SPEED := 16.0
## Noise texture the lines are cut from (built-in NoiseTexture2D, no asset).
const SPEED_LINES_NOISE_SIZE := 512
const SPEED_LINES_NOISE_FREQ := 0.08
const GOAL_UNLOCK_GROUP := &"rs_goal_unlock"
## Group of the beans chaos mode spawns (freed by clear_chaos_bodies at its end).
const CHAOS_BODY_GROUP := &"rs_chaos_beans"
# Below the goal bar (99) and every transient effect, so the HUD stays readable.
const SPEED_LINES_LAYER := 98
const SPEED_LINES_FADE_S := 0.3

## Queue: at most this many bundles WAIT (two goals unlocking back to back);
## a waiting one older than MAX_AGE_S is skipped (cosmetic, a moment). MAX_AGE_S
## outlasts two chaos bundles and their gaps (33 s), even two that run into the
## watchdog (43 s), so a goal unlock behind them still plays.
const QUEUE_CAP := 2
const QUEUE_GAP_S := 0.5
const MAX_AGE_S := 45.0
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
## The last chaos bundle: the size given to each bean wave that ran, beans
## actually added, and shake impulses applied.
var last_wave_sizes := PackedInt32Array()
var last_beans_spawned := 0
var last_shake_pulses := 0
## Beans the last chaos end cleanup freed (clear_chaos_bodies).
var last_beans_cleared := 0

var _gen := 0
var _speed_layer: CanvasLayer
## Built once by _speed_lines_material(), then reused.
var _speed_mat: ShaderMaterial
var _speed_noise: NoiseTexture2D
# The snow was turned on by a bundle (so the bundle turns it off again).
var _snow_owned := false
# SNOW_BOOST keys -> the material's values before the boost (empty = not boosted).
var _snow_saved: Dictionary = {}
# The bundle's own bottom fire (RSPhysicsScene.start_bottom_fire), null if none.
var _fire_tween: Tween
# Bean budget of the running chaos bundle (-1 = not set yet) and waves to come.
var _beans_left := -1
var _bean_waves_left := 0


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
	return _run_bundle(e, "goal unlock")


## Plays a bundle as another feature's reward (RSChatTemp), through the same
## queue. That feature has its own toggle: goal_unlock_effects_enabled is not
## checked. `source` names it in the queue's logs. Only runs on an idle queue, so
## it never takes a waiting slot from a goal unlock. True if it was accepted.
func play_reward(effect_key: String, source: String) -> bool:
	if queue.is_busy():
		_log.i("Reward from %s not run: the goal unlock queue is busy" % source)
		return false
	return _run_bundle(effects.find(resolve_key(effect_key)), source)


func _run_bundle(e: RSEffects.Entry, source: String) -> bool:
	queue.watchdog_s = maxf(chaos_s(), celebration_s()) + WATCHDOG_MARGIN_S
	var d := RSTwitchEventData.new()
	d.display_name = source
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


## Stops what a bundle left on screen (speed lines, its snow and snow boost, its
## bottom fire) and makes a running bundle's coroutine, bean waves and shake
## pulses return quietly. Also the queue's abort hook. Zero-G already started
## finishes on its own schedule (gravity back 5 s after its end). Does not free
## chaos beans (only a chaos bundle's end does, clear_chaos_bodies).
func stop_now() -> void:
	_gen += 1
	_end_visuals()


## Frees every bean chaos mode spawned (CHAOS_BODY_GROUP) through
## RSPhysicsScene.clear_bodies: silent, instant, no is_nuking. Other bodies and
## the laser stay; gravity is not touched. Called at the end of a chaos bundle
## that played to its end. Returns the number freed (obj_count drops at the end
## of the frame, when they leave the tree).
func clear_chaos_bodies() -> int:
	var ps: RSPhysicsScene = RS.physic_scene
	if not is_instance_valid(ps):
		return 0
	return ps.clear_bodies(CHAOS_BODY_GROUP)


## Waves in CHAOS_PLAN (one per STEP_BEANS entry).
static func bean_waves() -> int:
	var n := 0
	for step: Array in CHAOS_PLAN:
		if step[1] == STEP_BEANS:
			n += 1
	return n


## The chaos bean total before the body cap: beans_override (tests) if > 0,
## else CHAOS_BEANS.
func chaos_beans() -> int:
	return beans_override if beans_override > 0 else CHAOS_BEANS


## True while the bundle's own bottom fire runs.
func is_fire_showing() -> bool:
	return _fire_tween != null and _fire_tween.is_valid() and _fire_tween.is_running()


## True while the snow material carries SNOW_BOOST (smoke test hook).
func is_snow_boosted() -> bool:
	return not _snow_saved.is_empty()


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
	last_wave_sizes = PackedInt32Array()
	last_beans_spawned = 0
	last_shake_pulses = 0
	last_beans_cleared = 0
	_beans_left = -1
	_bean_waves_left = bean_waves()
	var total := chaos_s()
	var t0 := Time.get_ticks_msec()
	_log.i("Chaos mode for %.1f s" % total)
	for step: Array in CHAOS_PLAN:
		var share := float(step[0])
		var wait_s: float = share * total - float(Time.get_ticks_msec() - t0) / 1000.0
		if wait_s > 0.0:
			await get_tree().create_timer(wait_s).timeout
			if gen != _gen:
				return
		_chaos_step(str(step[1]), share, total, gen)
	var left_s: float = total - float(Time.get_ticks_msec() - t0) / 1000.0
	if left_s > 0.0:
		await get_tree().create_timer(left_s).timeout
		if gen != _gen:
			return
	# Also ends bean waves / shake pulses still running (only at tiny scales).
	stop_now()
	# End cleanup: chaos mode's own beans go, nothing else (see the header).
	last_beans_cleared = clear_chaos_bodies()
	_log.i("Chaos mode over (steps %s, skipped %s, beans %d in waves %s, shake impulses %d, beans cleared %d)" % [
		last_steps, last_skipped, last_beans_spawned, last_wave_sizes, last_shake_pulses, last_beans_cleared])
	effect_finished.emit(KEY_CHAOS)


func _chaos_step(step: String, share: float, total: float, gen: int) -> void:
	if step == STEP_SPEED_LINES:
		if _show_speed_lines():
			last_steps.append(step)
		else:
			_skip(step, "material missing")
		return
	if step == STEP_SNOW:
		var why := _show_snow(true)
		if why.is_empty():
			last_steps.append(step)
		else:
			_skip(step, why)
		return
	if step == STEP_BEANS:
		_bean_waves_left -= 1
	var reason := physics_block_reason()
	if not reason.is_empty():
		_stop_fire()
		_skip(step, reason)
		return
	var ps: RSPhysicsScene = RS.physic_scene
	if step == STEP_BEANS:
		if _beans_left < 0:
			_beans_left = maxi(mini(chaos_beans(), ps.SHARD_BODIES_CAP - ps.obj_count), 0)
			if _beans_left == 0:
				_skip(step, "body cap %d reached" % ps.SHARD_BODIES_CAP)
				return
		if _beans_left <= 0:
			_skip(step, "all beans given out")
			return
		var n: int = mini(ceili(float(_beans_left) / float(_bean_waves_left + 1)), WAVE_MAX)
		_beans_left -= n
		last_wave_sizes.append(n)
		_bean_wave(n, gen) # coroutine, not awaited: waves run alongside the bundle
	elif step == STEP_ZERO_G:
		# Every zero-G step's own ramp starts at ZERO_G_END, so a later pulse
		# never drops gravity back to 0 in the middle of an earlier one's ramp.
		RS.custom.zero_g("", null, PackedStringArray(["%.2f" % maxf((ZERO_G_END - share) * total, 1.0)]))
	elif step == STEP_SHAKE:
		_shake(gen) # coroutine, not awaited
	elif step == STEP_FIRE:
		_stop_fire()
		_fire_tween = ps.start_bottom_fire(maxf(total * FIRE_SHARE, FIRE_MIN_S))
	last_steps.append(step)


# One wave: n plain fake beans, BEAN_GAP_S apart. Stops when the bundle is
# stopped or over, on a nuke / closing / no physics scene, or at the body cap.
func _bean_wave(n: int, gen: int) -> void:
	var param := RSCustom.fake_beans_param()
	param.coll_mask = param.coll_layer + 0b001 # as spawn_fake_beans
	for i: int in n:
		if gen != _gen or not physics_block_reason().is_empty():
			return
		var ps: RSPhysicsScene = RS.physic_scene
		if ps.obj_count >= ps.SHARD_BODIES_CAP:
			return
		# One body (spawn_count 1), added right away, tagged for the end cleanup.
		ps.add_image_bodies(param, null, null, null, CHAOS_BODY_GROUP)
		last_beans_spawned += 1
		await get_tree().create_timer(BEAN_GAP_S).timeout


# One shake: SHAKE_PULSES impulses of SHAKE_IMPULSE. Stops like _bean_wave.
func _shake(gen: int) -> void:
	for i: int in SHAKE_PULSES:
		if gen != _gen or not physics_block_reason().is_empty():
			return
		RS.physic_scene.shake_bodies(SHAKE_IMPULSE)
		last_shake_pulses += 1
		await get_tree().create_timer(SHAKE_GAP_S).timeout


# Stops the bundle's own bottom fire. Hidden again unless a nuke runs (the
# nuke's own fire shows and hides it then).
func _stop_fire() -> void:
	if _fire_tween == null:
		return
	if _fire_tween.is_valid():
		_fire_tween.kill()
	_fire_tween = null
	var ps: RSPhysicsScene = RS.physic_scene
	if not is_instance_valid(ps) or ps.is_nuking:
		return
	var fire := ps.get_node_or_null("fire") as CanvasItem
	if fire != null:
		ps.tweak_flames_height(0.0)
		fire.hide()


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


# "" when the snow is now on (and owned by this bundle), else why not. boost:
# also apply SNOW_BOOST (chaos mode), undone by _end_visuals.
func _show_snow(boost: bool = false) -> String:
	var snow: ColorRect = RS.manadono_snow
	if not is_instance_valid(snow):
		return "no snow node"
	if snow.visible:
		return "already snowing"
	if boost:
		_boost_snow(snow)
	snow.show()
	_snow_owned = true
	return ""


func _boost_snow(snow: ColorRect) -> void:
	var mat := snow.material as ShaderMaterial
	if mat == null or not _snow_saved.is_empty():
		return
	for k: String in SNOW_BOOST:
		var v: Variant = mat.get_shader_parameter(k)
		if v == null:
			continue # not a parameter of this shader: leave it alone
		_snow_saved[k] = v
		mat.set_shader_parameter(k, SNOW_BOOST[k])


func _restore_snow() -> void:
	if _snow_saved.is_empty():
		return
	var snow: ColorRect = RS.manadono_snow
	var mat: ShaderMaterial = null
	if is_instance_valid(snow):
		mat = snow.material as ShaderMaterial
	if mat != null:
		for k: String in _snow_saved:
			mat.set_shader_parameter(k, _snow_saved[k])
	_snow_saved = {}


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
	_restore_snow()
	_stop_fire()
#endregion
