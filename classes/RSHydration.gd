extends Node
class_name RSHydration
## "Hydration Check" channel-point reward: the overlay fills up with water from
## the bottom edge, stays full for a moment, then drains out again. Created in
## code under Modules by RSMain.start_everything (RS.hydration).
##
## Generic (not behind kevin_channel_extras). The reward entry in
## RSCustom._build_effects runs through `queue`, so redemptions play one after
## the other, never two at once.
##
## Drawn by one full-screen ColorRect with shaders/water_fill.gdshader. The water
## is semi-transparent and does not refract what is behind it: the desktop under
## the overlay window can't be read. Click-through: see RSOnScreen (the rect
## ignores the mouse and never joins the "UI" group).

static var _log: TwitchLogger = TwitchLogger.new(&"RSHydration")

## Channel-point reward title, matched exactly (case-sensitive).
const REWARD_TITLE := "Hydration Check"
const SHADER := "res://shaders/water_fill.gdshader"
const HYDRATION_GROUP := &"rs_hydration"
## Above the panels and physics objects, below everything event-driven: the
## chaos speed lines (98), goal bar (99), follow/raid/sub alerts and custom
## videos (100), Cheer! (101), slots, thanks, roulette and the jumpscare (128).
const HYDRATION_LAYER := 97

## One run: the water rises, stays full, drains.
const FILL_S := 4.0
const HOLD_S := 2.5
const DRAIN_S := 3.0

## At most this many redemptions WAIT behind the running one; more are dropped.
const QUEUE_CAP := 2
const QUEUE_GAP_S := 0.5
## Queue watchdog = the length of a run plus this.
const WATCHDOG_MARGIN_S := 5.0

var queue := RSEffects.Queue.new("hydration", QUEUE_CAP, QUEUE_GAP_S)
## Tests only: scales the length of a run (> 0).
var seconds_scale := 1.0
## Runs started, and runs that drained to the end (read by tests/smoke_all.gd).
var runs := 0
var finished_runs := 0
## Current water level: 0 = no water on screen, 1 = the whole screen is filled.
var level := 0.0

var _shader: Shader
var _layer: CanvasLayer
var _mat: ShaderMaterial
## Bumped by stop_now(): a run whose number is no longer current does nothing
## more when its timer ends.
var _gen := 0


func _init() -> void:
	queue.watchdog_s = FILL_S + HOLD_S + DRAIN_S + WATCHDOG_MARGIN_S


func start() -> void:
	# Load the shader at boot, not on the first redemption.
	_load_shader.call_deferred()


## Length of one run in seconds.
func run_s() -> float:
	return (FILL_S + HOLD_S + DRAIN_S) * _scale()


func is_showing() -> bool:
	return is_instance_valid(_layer) and not _layer.is_queued_for_deletion()


## One run, awaited to its end by the queue (RSEffects.Queue).
func play() -> void:
	stop_now()
	var gen := _gen
	if not _load_shader():
		return
	runs += 1
	var layer := _show_water()
	# Bound to the layer, so freeing the layer also stops the animation.
	var tw := layer.create_tween()
	tw.tween_method(_set_level, 0.0, 1.0, FILL_S * _scale()) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	tw.tween_interval(HOLD_S * _scale())
	tw.tween_method(_set_level, 1.0, 0.0, DRAIN_S * _scale()) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_log.i("Hydration: run %d (%.2f s)" % [runs, run_s()])
	# A timer, not tw.finished: that never fires once stop_now freed the layer.
	await get_tree().create_timer(run_s()).timeout
	if gen != _gen:
		return
	finished_runs += 1
	_remove_water()


## Removes the water at once. Also the queue's abort hook.
func stop_now() -> void:
	_gen += 1
	_remove_water()


func _scale() -> float:
	return seconds_scale if seconds_scale > 0.0 else 1.0


func _load_shader() -> bool:
	if _shader == null:
		_shader = load(SHADER) as Shader
	if _shader == null:
		_log.e("Hydration: could not load %s, no water" % SHADER)
	return _shader != null


func _show_water() -> CanvasLayer:
	_layer = RSOnScreen.make_layer(HYDRATION_LAYER, "HydrationLayer")
	_layer.add_to_group(HYDRATION_GROUP)
	_mat = ShaderMaterial.new()
	_mat.shader = _shader
	_set_level(0.0)
	var rect := ColorRect.new()
	rect.name = "water"
	# ColorRect defaults to MOUSE_FILTER_STOP: keep the overlay click-through.
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.material = _mat
	rect.set_anchors_preset(Control.PRESET_FULL_RECT)
	rect.resized.connect(_update_aspect.bind(rect))
	_layer.add_child(rect)
	add_child(_layer)
	_update_aspect(rect)
	return _layer


func _remove_water() -> void:
	if is_instance_valid(_layer):
		_layer.queue_free()
	_layer = null
	_mat = null
	level = 0.0


func _set_level(value: float) -> void:
	# The freed layer's tween may still step once in the frame it is stopped.
	if _mat == null:
		return
	level = value
	_mat.set_shader_parameter("level", value)


## Keeps bubbles round and waves the same length on any screen shape.
func _update_aspect(rect: ColorRect) -> void:
	var mat := rect.material as ShaderMaterial
	if mat != null and rect.size.x > 0.0 and rect.size.y > 0.0:
		mat.set_shader_parameter("aspect", rect.size.x / rect.size.y)
