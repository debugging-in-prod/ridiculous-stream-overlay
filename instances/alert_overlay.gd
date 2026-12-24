
extends Control
class_name RSAlertOverlay

const BAR_PACK = preload("res://instances/alert_bar.tscn")
const WHEEL_PACK = preload("res://instances/the_wheel_of_random.tscn")
const ACCENT_COLOUR = "#f737d0"
const PRE = "[color=%s][shake]" % ACCENT_COLOUR
const SUF = "[/shake][/color]"
const DURATION = 10.0


@onready var sfx_alert = %sfx_alert
@onready var vb_cnt: VBoxContainer = %vb_cnt

## Tests only: > 0 runs the stop-stream countdown for this many seconds instead
## of DURATION. 0 (production): DURATION, 10 s.
var stop_streaming_duration_override: float = 0.0


func _ready():
	set_process(false)

func start():
	hide()
	vb_cnt.child_entered_tree.connect(func(_n): visible = true)
	vb_cnt.child_exiting_tree.connect(func(_n): visible = vb_cnt.get_child_count() > 1)


## Turn Stream Off (RSCustom._start_turn_stream_off): countdown banner, then
## RS.custom.stop_streaming (OBS StopStream). `who` is the viewer's name (the
## caller resolves the fallback). No cancel button: the stream ends when the
## countdown does. Returns the bar (freed when the countdown ends).
func initialize_stop_streaming(who: String, message: String) -> Node:
	var bbcode := "{user} will forcefully end the strem in {sec_left} s\nbecause {message}."
	bbcode = RSAlertOverlay.decorate_all_tags(bbcode, PRE, SUF)
	bbcode = bbcode.format(
		{"user": RSAlertOverlay.escape_bbcode(who),
		"message": RSAlertOverlay.escape_bbcode(message)})
	#var callable : Callable = (func(): print("Shut down activated") )
	var callable : Callable = RS.custom.stop_streaming
	return instantiate_new_bar(bbcode, callable, stop_streaming_duration(), false)


## Seconds of the stop-stream countdown: DURATION unless a test shortened it.
func stop_streaming_duration() -> float:
	return stop_streaming_duration_override if stop_streaming_duration_override > 0.0 else DURATION


## Viewer text shown literally in a bbcode label: "[" becomes "[lb]".
static func escape_bbcode(text: String) -> String:
	return text.replace("[", "[lb]")


func initialize_raid(user: RSUser, to_user : RSUser, message: String = "") -> void:
	# A user is null when the lookup failed (RSTwitchApi logged why).
	if to_user == null:
		push_warning("Raid not started: the channel to raid could not be looked up")
		return
	var bbcode := "{user} is starting a raid to {to_user}\nbecause {message}."
	bbcode = RSAlertOverlay.decorate_all_tags(bbcode, PRE, SUF)
	bbcode = bbcode.format(
		{"user": user.display_name if user != null else "Someone",
		"to_user": to_user.display_name,
		"message": message,
		})
	var callable : Callable = RS.twitch_api.raid.bind(str(to_user.user_id))
	instantiate_new_bar(bbcode, callable)


func wheel_of_random_raid(launched_by: RSUser, message: String = "") -> void:
	RS.twitch_api.chat("Raid random wheel is broken! I will fix it when I can!")
	return # TODO: fix wheel of random
	await RS.user_mng.refresh_live_streamers()
	var online: PackedStringArray = (RS.user_mng.known.keys())
	if online.is_empty():
		return
	var wheel: RSWheelOfRandom = WHEEL_PACK.instantiate()
	vb_cnt.add_child(wheel)
	wheel.start(online)
	wheel.winner_selected.connect(raid_selected_username.bind(launched_by, message))
func raid_selected_username(to_username: String, from_user: RSUser, message: String = "") -> void:
	var user_to_raid: RSUser = await RS.user_mng.get_any_user_from_username(to_username)
	initialize_raid(from_user, user_to_raid, message)


## `cancellable` false hides the bar's close (cancel) button. Returns the new bar.
func instantiate_new_bar(bbcode: String, callable_with_bindings: Callable, duration := DURATION, cancellable := true) -> Node:
	sfx_alert.play()
	var new_bar := BAR_PACK.instantiate()
	vb_cnt.add_child(new_bar)
	new_bar.start(bbcode, callable_with_bindings, duration, cancellable)
	show()
	return new_bar

static func decorate_all_tags(text: String, prefix: String, suffix: String) -> String:
	var regex = RegEx.new()
	#regex.compile("\\{(.*?)\\}")
	regex.compile("\\{")
	text = regex.sub(text, prefix+"{", true)
	regex.compile("\\}")
	text = regex.sub(text, "}"+suffix, true)
	return text
