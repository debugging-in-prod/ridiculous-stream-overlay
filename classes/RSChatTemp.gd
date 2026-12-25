## Chat activity temperature (issue #116): a thin vertical "thermostat" strip on
## the overlay's left edge (x 0, full viewport height) that fills from the bottom
## as chat gets busier, and a reward when chat reaches the target.
##
## No class_name on purpose (RSBoot's class cache check stays untouched):
##   const ChatTemp := preload("res://classes/RSChatTemp.gd")
## RS.chat_temp is one created by RSMain.start_everything() under Modules and
## started with the other relay consumers (RSMain._start_sources).
##
## Input: RSNivekRelay.chat_activity_received, live state frames from nivek,
## which reads chat and measures the rate. Nothing here sees a chat message.
##
## Display: msgs_per_min / RSSettings.chat_temp_target_mpm clamped to 0..1, or
## the frame's own level when it has no msgs_per_min (displayed_level). The strip
## follows it smoothly. It always shows the live temperature: neither a trigger
## nor a cooldown resets it. After SILENCE_S without a frame, or when the stream
## is offline (live false), it cools to 0.
##
## Trigger: only with the strip full (displayed level 1.0), so the target here
## decides, not nivek's own. Either of
## - the level reaching 1.0, also while nivek reports its own cooldown;
## - nivek's `triggered` flag on a frame that fills the strip.
## A frame that does both is one trigger, and a re-sent triggered frame (same ts)
## is ignored. After a reward was accepted, every trigger is ignored for
## chat_temp_cooldown_s, whatever nivek sends. The cooldown doesn't use up the
## rise to 1.0: chat still (or again) at the target when it ends triggers then.
##
## Reward: chat_temp_reward ("celebration" or "chaos") through
## RSGoalUnlock.play_reward, which refuses it while a goal unlock effect plays or
## waits (no cooldown starts then). Its own toggle is chat_temp_reward_enabled;
## goal_unlock_effects_enabled does not matter here. With the strip off
## (chat_temp_enabled) there is no reward either.
##
## Built with RSOnScreen: click-through (mouse ignored, not in the "UI" group).
extends Node

static var _log: RSLog = RSLog.new(&"RSChatTemp")

const CHAT_TEMP_GROUP := &"rs_chat_temp"
## Under the goal bar (RSGoalBar.GOAL_LAYER, 99) and the speed lines (98).
const CHAT_TEMP_LAYER := 96
## Seconds without a frame before the strip cools down (nivek's contract: about
## 30 s; steady chat gets a frame every 10 s, so one lost frame doesn't show).
const SILENCE_S := 30.0
## Share of the remaining way covered per second (exponential, so the same at any
## frame rate): about 1 s to get most of the way.
const FOLLOW_RATE := 3.0
## Closer than this to the target: snap to it.
const SNAP := 0.002
const TRACK_COLOR := Color(0.0, 0.0, 0.0, 0.3)
## [level, colour], cold to hot (level_color blends between them).
const COLOR_STOPS: Array = [
	[0.0, Color("3f8cff")], [0.4, Color("3fd46b")], [0.7, Color("ffd23f")], [1.0, Color("ff3b30")],
]
## Above this level the fill pulses: blended up to PULSE_STRENGTH towards white
## and back every PULSE_S.
const PULSE_LEVEL := 0.9
const PULSE_STRENGTH := 0.25
const PULSE_S := 1.2

## Level the strip shows right now, 0..1 (follows target_level()).
var shown_level := 0.0
## Frames received, rewards accepted by RSGoalUnlock, and triggers that played
## nothing: inside the cooldown, switched off, or refused (its queue was busy).
var frames := 0
var rewards := 0
var cooldown_skips := 0
var suppressed := 0
var refused := 0

var _started := false
# Latest frame (RSNivekRelay.chat_activity_parse shape) and when it arrived.
var _frame: Dictionary = {}
var _frame_ms := 0
# The latest frame was at the target outside the cooldown (only the way up
# triggers). Stays false during the cooldown, see on_chat_activity.
var _was_hot := false
# ts of the last triggered frame, to ignore the same frame sent again.
var _trigger_ts := ""
# Time.get_ticks_msec() of the last accepted reward, -1 = none yet.
var _reward_ms := -1
var _pulse_t := 0.0
var _layer: CanvasLayer
var _root: Control
var _track: ColorRect
var _fill: ColorRect


func _ready() -> void:
	set_process(false) # only while the strip is on screen


func start() -> void:
	if _started:
		return
	_started = true
	if RS.nivek_relay:
		RS.nivek_relay.chat_activity_received.connect(on_chat_activity)
	get_viewport().size_changed.connect(_relayout)
	apply_settings()
	_log.i("Started (enabled=%s reward=%s '%s')" % [
		RS.settings.chat_temp_enabled, RS.settings.chat_temp_reward_enabled, RS.settings.chat_temp_reward])


#region Public API
## RSNivekRelay.chat_activity_received: one live state frame.
func on_chat_activity(data: Dictionary) -> void:
	frames += 1
	_frame = data
	_frame_ms = Time.get_ticks_msec()
	var live: bool = data["live"]
	var hot: bool = live and displayed_level(data) >= 1.0
	var reached: bool = hot and not _was_hot and cooldown_left_s() <= 0.0
	var flagged: bool = hot and bool(data["triggered"]) and not _is_repeated_trigger(str(data["ts"]))
	if flagged or reached:
		_trigger("nivek" if flagged else "target reached")
	# After the trigger, so a reward that just started the cooldown counts too:
	# chat that is still hot when the cooldown ends triggers again.
	_was_hot = hot and cooldown_left_s() <= 0.0


## Re-reads the settings after a config change: shows, hides or resizes the
## strip. Never shows it before start().
func apply_settings() -> void:
	if not _started or not RS.settings.chat_temp_enabled:
		hide_now()
		return
	if not is_showing():
		_build()
	_relayout()


func is_showing() -> bool:
	return is_instance_valid(_layer) and not _layer.is_queued_for_deletion()


func hide_now() -> void:
	set_process(false)
	if is_instance_valid(_layer):
		_layer.queue_free()
	_layer = null
	_root = null
	_track = null
	_fill = null
	shown_level = 0.0


## The level the strip moves to: the latest frame's, or 0 before the first frame,
## while offline and after SILENCE_S of silence.
func target_level() -> float:
	if _frame.is_empty() or not bool(_frame["live"]) or is_silent():
		return 0.0
	return displayed_level(_frame)


func is_silent() -> bool:
	return float(Time.get_ticks_msec() - _frame_ms) / 1000.0 >= SILENCE_S


func is_pulsing() -> bool:
	return shown_level > PULSE_LEVEL


## Seconds until a trigger can play a reward again (0 = now).
func cooldown_left_s() -> float:
	if _reward_ms == -1:
		return 0.0
	var cooldown: int = clampi(RS.settings.chat_temp_cooldown_s, RSSettings.CHAT_TEMP_COOLDOWN_MIN_S, RSSettings.CHAT_TEMP_COOLDOWN_MAX_S)
	return maxf(float(cooldown) - float(Time.get_ticks_msec() - _reward_ms) / 1000.0, 0.0)


## Strip width in pixels, kept within the allowed range.
static func bar_width() -> float:
	return float(clampi(RS.settings.chat_temp_width, RSSettings.CHAT_TEMP_WIDTH_MIN, RSSettings.CHAT_TEMP_WIDTH_MAX))


## The level a frame stands for, 0..1 (see Display in the header).
static func displayed_level(data: Dictionary) -> float:
	var mpm: float = data["msgs_per_min"]
	if mpm < 0.0:
		return clampf(float(data["level"]), 0.0, 1.0)
	return clampf(mpm / float(maxi(RS.settings.chat_temp_target_mpm, 1)), 0.0, 1.0)


## Colour for a level: blue, green, yellow, red (COLOR_STOPS).
static func level_color(level: float) -> Color:
	var prev: Array = COLOR_STOPS[0]
	for stop: Array in COLOR_STOPS:
		var at: float = stop[0]
		var from: float = prev[0]
		if level <= at:
			if at <= from:
				return stop[1]
			return (prev[1] as Color).lerp(stop[1], (level - from) / (at - from))
		prev = stop
	return prev[1]
#endregion


#region Trigger
# True when this triggered frame was already handled (same ts). A frame without
# a ts can't be told apart; the cooldown covers it.
func _is_repeated_trigger(ts: String) -> bool:
	if ts.is_empty():
		return false
	if ts == _trigger_ts:
		return true
	_trigger_ts = ts
	return false


func _trigger(reason: String) -> void:
	if not RS.settings.chat_temp_enabled or not RS.settings.chat_temp_reward_enabled:
		suppressed += 1
		_log.i("Chat temperature trigger (%s): reward is off" % reason)
		return
	var left_s := cooldown_left_s()
	if left_s > 0.0:
		cooldown_skips += 1
		_log.i("Chat temperature trigger (%s) ignored: cooldown, %.0f s left" % [reason, left_s])
		return
	if not RS.goal_unlock or not RS.goal_unlock.play_reward(RS.settings.chat_temp_reward, "chat temperature"):
		# Nothing plays, so no cooldown starts.
		refused += 1
		_log.w("Chat temperature trigger (%s): reward refused" % reason)
		return
	rewards += 1
	_reward_ms = Time.get_ticks_msec()
	_log.i("Chat temperature trigger (%s): reward '%s'" % [reason, RS.settings.chat_temp_reward])
#endregion


#region Drawing
func _process(delta: float) -> void:
	if not is_showing():
		set_process(false)
		return
	var target := target_level()
	shown_level = lerpf(shown_level, target, 1.0 - exp(-FOLLOW_RATE * delta))
	if absf(shown_level - target) < SNAP:
		shown_level = target
	_pulse_t = fmod(_pulse_t + delta, PULSE_S) if is_pulsing() else 0.0
	_draw_level()


func _draw_level() -> void:
	var h: float = _root.size.y * shown_level
	_fill.position = Vector2(0.0, _root.size.y - h)
	_fill.size = Vector2(_root.size.x, h)
	var color := level_color(shown_level)
	if is_pulsing():
		var wave: float = 0.5 - 0.5 * cos(TAU * _pulse_t / PULSE_S)
		color = color.lerp(Color.WHITE, PULSE_STRENGTH * wave)
	_fill.color = color


func _build() -> void:
	hide_now()
	_layer = RSOnScreen.make_layer(CHAT_TEMP_LAYER, "ChatTempLayer")
	_layer.add_to_group(CHAT_TEMP_GROUP)
	_root = Control.new()
	_root.name = "chat_temp_root"
	_root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_track = _make_rect("chat_temp_track", TRACK_COLOR)
	_fill = _make_rect("chat_temp_fill", level_color(0.0))
	_root.add_child(_track)
	_root.add_child(_fill)
	_layer.add_child(_root)
	add_child(_layer)
	set_process(true)


static func _make_rect(rect_name: String, color: Color) -> ColorRect:
	var rect := ColorRect.new()
	rect.name = rect_name
	rect.color = color
	# ColorRect defaults to MOUSE_FILTER_STOP: keep the overlay click-through.
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return rect


# New width or viewport size: the whole left edge, from y 0 to the bottom.
func _relayout() -> void:
	if not is_showing():
		return
	_root.position = Vector2.ZERO
	_root.size = Vector2(bar_width(), get_viewport().get_visible_rect().size.y)
	_track.size = _root.size
	_draw_level()
#endregion
