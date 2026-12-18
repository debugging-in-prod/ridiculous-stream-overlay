extends Node
class_name RSThanks
## Viewer credit for paid triggers (Feature A): a short banner naming who did
## what ("viewer123 unleashed Beans!") plus a thank-you line. Created in code
## under Modules by RSMain.start_everything (RS.thanks), like RSEventAlerts,
## RSCheer and RSSlots.
##
## Credited (from RSCustom, after the relay-id dedupe, so a duplicate id never
## makes a second banner): cheers (on_cheered, relay or direct Twitch path) and
## power-ups / extension SKUs whose effect was accepted (RSEffects.run returned
## STARTED or QUEUED). Not channel-point redemptions, not slots. Replays after a
## restart are credited like live events, same as the effects they credit.
## Never shows the Bits amount, plays no sound. One exception (Feature B5,
## credit_goal): the group goal banner names nivek's top contributor with their
## Bits total, or thanks chat when there is none; RSGoalUnlock calls it once per
## live, fresh unlock (never for a replayed one).
##
## Banners run one at a time through their own RSEffects.Queue ("thanks"), so a
## burst lines up instead of overlapping. It is separate from the paid queues,
## so a banner never delays or skips the paid effect it credits.
## Region: its own CanvasLayer near the bottom edge (see region()), clear of the
## event alerts (top band) and the slots corner (top right); it never evicts an
## alert. Built with RSOnScreen, so it stays click-through.

static var _log: TwitchLogger = TwitchLogger.new(&"RSThanks")

## Emitted when a banner appears (read by tests/smoke_all.gd).
signal banner_shown(text: String)

const KIND_CHEER := &"cheer"
const KIND_POWER_UP := &"power_up"
const KIND_EXTENSION := &"extension"
## Group goal unlocked (credit_goal).
const KIND_GOAL := &"goal"

## Position presets (RSSettings.thanks_position). Unknown values fall back to
## PRESET_BOTTOM_CENTER.
const PRESET_BOTTOM_CENTER := "bottom_center"
const PRESET_LOWER_RIGHT := "lower_right"
const PRESETS: Array[String] = [PRESET_BOTTOM_CENTER, PRESET_LOWER_RIGHT]

const THANKS_LINE := "Thank you!"
## Shown for an anonymous cheer (the caller passes it as the name).
const ANONYMOUS := "Anonymous"
## Shown when there is no name, and always for extension purchases.
const NO_NAME := "A viewer"
const NAME_MAX := RSSlots.SLOTS_TEXT_MAX # same cut as the slots widget
const LABEL_MAX := 32
const PREVIEW_NAME := "viewer123"
const PREVIEW_LABEL := "Beans"
## Goal banner (credit_goal): name shown for an anonymous top cheer, and the
## second line when there is no top contributor to name.
const GOAL_ANONYMOUS := "An anonymous cheerer"
const GOAL_CHAT_LINE := "Thanks, chat!"
## Goal banner main line: up to this many characters at THANKS_FONT_SIZE;
## longer text shrinks the font (not below GOAL_FONT_MIN) before the ellipsis.
const GOAL_FIT_CHARS := 36
const GOAL_FONT_MIN := 28

const THANKS_GROUP := &"rs_thanks"
# Above the event alerts (100), the cheerleaders (101) and slots (102), below
# JumpscareLayer (128).
const THANKS_LAYER := 103
## Banner box at fit 1; the width shrinks on narrow viewports.
const THANKS_SIZE := Vector2(900.0, 120.0)
## Gap to the bottom edge (and to the right edge for lower_right).
const THANKS_MARGIN := 48.0
const THANKS_FONT_SIZE := 48
const THANKS_LINE_FONT_SIZE := 30
const THANKS_COLOR := Color("ffd23f")
const THANKS_LINE_COLOR := Color.WHITE
const THANKS_POP_S := 0.25
const THANKS_POP_SCALE := 0.6
const THANKS_FADE_OUT_S := 0.3

const DURATION_MIN_S := 2.0
const DURATION_MAX_S := 8.0

## Queue: at most this many banners WAIT (the one showing isn't counted); a
## newer credit beyond that is dropped (warning logged by RSEffects.Queue). No
## age skip: at the default 3.5 s the full queue clears in about 33 s
## (9 x (3.5 + 0.2)), so a banner is never very late.
const QUEUE_CAP := 8
const QUEUE_GAP_S := 0.2

var queue := RSEffects.Queue.new("thanks", QUEUE_CAP, QUEUE_GAP_S)
## Banners shown, credits accepted into the queue, and credits refused because
## the banner is off (thanks_enabled) or the cheer was below thanks_min_bits.
## Dropped credits (full queue): dropped (= queue.dropped).
var shown := 0
var credited := 0
var suppressed := 0
var dropped: int:
	get:
		return queue.dropped
## Tests only: > 0 shows each banner this many seconds instead of
## RSSettings.thanks_duration_s (no clamp).
var seconds_override := 0.0
var _layer: CanvasLayer
var _root: Control
var _text := ""
## Bumped per banner, so a banner's coroutine only clears the state it set.
var _gen := 0


func _init() -> void:
	# Longest banner is DURATION_MAX_S; leave room so the watchdog only fires on
	# a real hang.
	queue.watchdog_s = DURATION_MAX_S + 4.0


func start() -> void:
	_log.i("Started (enabled=%s position=%s duration=%.1f s min_bits=%d)" % [
		RS.settings.thanks_enabled, preset_or_default(RS.settings.thanks_position),
		duration_s(), RS.settings.thanks_min_bits])


#region Public API
## Credits one paid trigger: kind KIND_CHEER / KIND_POWER_UP / KIND_EXTENSION,
## who = the viewer's name (sanitised; "" -> NO_NAME; ignored for extensions),
## label = the effect's RSEffects Entry.label (ignored for cheers), bits = the
## cheer amount (compared with thanks_min_bits, never shown). True if the
## banner was queued; false if off, below min bits, or dropped (full queue).
func credit(kind: StringName, who: String, label: String = "", bits: int = 0) -> bool:
	if not RS.settings.thanks_enabled:
		suppressed += 1
		_log.i("Thanks (%s) not shown: thanks_enabled is off" % kind)
		return false
	if kind == KIND_CHEER and bits < RS.settings.thanks_min_bits:
		suppressed += 1
		_log.i("Thanks (cheer) not shown: below thanks_min_bits (%d)" % RS.settings.thanks_min_bits)
		return false
	return _enqueue(kind, banner_text(kind, who, label))


## Thanks for an unlocked group goal (RSGoalUnlock): names the top contributor
## (RSNivekRelay.top_contributor_parse shape, {} = none) with their Bits, or
## thanks chat (goal_banner). Off when thanks_enabled is off. A top contributor
## below thanks_min_bits is not named (the chat banner shows instead). True if
## the banner was queued.
func credit_goal(title: String, top: Dictionary) -> bool:
	if not RS.settings.thanks_enabled:
		suppressed += 1
		_log.i("Thanks (goal) not shown: thanks_enabled is off")
		return false
	if not top.is_empty() and int(top.get("bits", 0)) < RS.settings.thanks_min_bits:
		_log.i("Goal top contributor below thanks_min_bits (%d), not named" % RS.settings.thanks_min_bits)
		top = {}
	var t := goal_banner(title, top)
	return _enqueue(KIND_GOAL, t[0], t[1])


## The config panel's "Preview" button (and screenshot harnesses): queues a
## sample banner "<name> unleashed Beans!" even when the banner is turned off.
func preview(viewer_name: String = PREVIEW_NAME) -> bool:
	return _enqueue(KIND_POWER_UP, banner_text(KIND_POWER_UP, viewer_name, PREVIEW_LABEL))


## Sets RS.settings.thanks_position (unknown -> bottom_center) and moves a banner
## that is showing. Does not mark settings dirty: the config panel does that.
func set_position_preset(preset: String) -> void:
	RS.settings.thanks_position = preset_or_default(preset)
	if is_showing() and is_instance_valid(_root):
		_root.position = current_region().position


func is_showing() -> bool:
	return is_instance_valid(_layer) and not _layer.is_queued_for_deletion()


## Main line of the banner on screen ("" when none). The second line is always
## THANKS_LINE.
func current_text() -> String:
	return _text if is_showing() else ""


## Where a banner goes now (current preset, current viewport).
func current_region() -> Rect2:
	return region(preset_or_default(RS.settings.thanks_position), get_viewport().get_visible_rect().size)


## Seconds a banner stays up: seconds_override, else thanks_duration_s clamped
## to DURATION_MIN_S..DURATION_MAX_S.
func duration_s() -> float:
	if seconds_override > 0.0:
		return seconds_override
	return clampf(RS.settings.thanks_duration_s, DURATION_MIN_S, DURATION_MAX_S)


## Removes the banner on screen (also the queue watchdog's abort hook).
func hide_now() -> void:
	if is_instance_valid(_layer):
		_layer.queue_free()
	_layer = null
	_root = null
	_text = ""
#endregion


#region Text and layout (static, testable without a tree)
## Name for the banner: control / zero-width / bidi characters dropped, trimmed,
## cut to NAME_MAX with an ellipsis (RSSlots.slots_clean_text); NO_NAME if empty.
static func clean_name(who: String) -> String:
	var n := RSSlots.slots_clean_text(who, NAME_MAX)
	return NO_NAME if n.is_empty() else n


## "<name> cheered!" for a cheer, "<name> unleashed <label>!" otherwise.
## Extension purchases always read NO_NAME. Never includes a Bits amount.
static func banner_text(kind: StringName, who: String, label: String) -> String:
	var n := NO_NAME if kind == KIND_EXTENSION else clean_name(who)
	if kind == KIND_CHEER:
		return "%s cheered!" % n
	var l := RSSlots.slots_clean_text(label, LABEL_MAX)
	if l.is_empty():
		l = "something"
	return "%s unleashed %s!" % [n, l]


## [main line, second line] of the goal banner. title is cleaned and cut to
## LABEL_MAX ("" -> RSGoalBar.TITLE_FALLBACK). top = {name, bits, anonymous}
## or {} (none):
##   "<name> topped the <title> goal with <bits> Bits!" / THANKS_LINE
##   (anonymous -> GOAL_ANONYMOUS, name "" -> NO_NAME, name cleaned)
##   no top: "Goal unlocked: <title>!" / GOAL_CHAT_LINE
static func goal_banner(title: String, top: Dictionary) -> PackedStringArray:
	var g := RSSlots.slots_clean_text(title, LABEL_MAX)
	if g.is_empty():
		g = RSGoalBar.TITLE_FALLBACK
	if top.is_empty():
		return PackedStringArray(["Goal unlocked: %s!" % g, GOAL_CHAT_LINE])
	var n := GOAL_ANONYMOUS if bool(top.get("anonymous", false)) else clean_name(str(top.get("name", "")))
	return PackedStringArray(["%s topped the %s goal with %d Bits!" % [n, g, maxi(int(top.get("bits", 0)), 0)], THANKS_LINE])


## Main line font size for a goal banner: THANKS_FONT_SIZE up to GOAL_FIT_CHARS
## characters, then shrunk in proportion, not below GOAL_FONT_MIN.
static func goal_font_size(text: String) -> int:
	if text.length() <= GOAL_FIT_CHARS:
		return THANKS_FONT_SIZE
	return maxi(GOAL_FONT_MIN, floori(float(THANKS_FONT_SIZE * GOAL_FIT_CHARS) / float(text.length())))


static func preset_or_default(preset: String) -> String:
	return preset if PRESETS.has(preset) else PRESET_BOTTOM_CENTER


## The banner box for a viewport of size vp: THANKS_SIZE (width capped to the
## viewport minus both margins), THANKS_MARGIN above the bottom edge; centered
## (bottom_center) or THANKS_MARGIN from the right edge (lower_right).
## At 1920x1080: bottom_center (510, 912, 900, 120), lower_right
## (972, 912, 900, 120); y 912..1032, below the event alerts (y 80..440) and
## the slots glow (y 0..345.6).
static func region(preset: String, vp: Vector2) -> Rect2:
	var w := minf(THANKS_SIZE.x, maxf(vp.x - 2.0 * THANKS_MARGIN, 0.0))
	var y := vp.y - THANKS_MARGIN - THANKS_SIZE.y
	var x := (vp.x - w) / 2.0
	if preset_or_default(preset) == PRESET_LOWER_RIGHT:
		x = vp.x - THANKS_MARGIN - w
	return Rect2(x, y, w, THANKS_SIZE.y)
#endregion


#region Queue and banner
# One Entry per credit (the text is baked into its callable). The event data
# only names the banner in the queue's drop warning (RSEffects.describe).
func _enqueue(kind: StringName, text: String, line: String = THANKS_LINE) -> bool:
	var font_size := goal_font_size(text) if kind == KIND_GOAL else THANKS_FONT_SIZE
	var e := RSEffects.Entry.new("thanks_%s" % kind, func(_u, _d): await _show(text, line, font_size))
	e.queue = queue
	e.abort = hide_now
	var d := RSTwitchEventData.new()
	d.display_name = text
	if not RSEffects.accepted(RSEffects.run(e, null, d)):
		return false
	credited += 1
	return true


# Awaited by the queue: shows one banner and returns when it is gone.
func _show(text: String, line: String = THANKS_LINE, font_size: int = THANKS_FONT_SIZE) -> void:
	hide_now()
	var dur := duration_s()
	var r := current_region()
	var layer := RSOnScreen.make_layer(THANKS_LAYER, "ThanksLayer")
	layer.add_to_group(THANKS_GROUP)
	layer.set_meta("thanks_text", text)
	layer.set_meta("thanks_line", line)

	var root := Control.new()
	root.name = "thanks_root"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.position = r.position
	root.size = r.size
	root.pivot_offset = r.size / 2.0

	var main_h := r.size.y * 0.6
	var lb := RSOnScreen.make_outlined_label("lb_thanks", text, font_size,
		THANKS_COLOR, Color.BLACK, 14, HORIZONTAL_ALIGNMENT_CENTER, TextServer.OVERRUN_TRIM_ELLIPSIS)
	lb.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lb.clip_text = true
	lb.position = Vector2.ZERO
	lb.size = Vector2(r.size.x, main_h)
	root.add_child(lb)
	var lb_line := RSOnScreen.make_outlined_label("lb_thanks_line", line, THANKS_LINE_FONT_SIZE,
		THANKS_LINE_COLOR, Color.BLACK, 10, HORIZONTAL_ALIGNMENT_CENTER)
	lb_line.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lb_line.position = Vector2(0.0, main_h)
	lb_line.size = Vector2(r.size.x, r.size.y - main_h)
	root.add_child(lb_line)
	layer.add_child(root)
	add_child(layer)
	_layer = layer
	_root = root
	_text = text
	_gen += 1
	var gen := _gen
	shown += 1

	# Pop in (scale + fade), hold, fade out. Bound to the layer, so freeing it
	# early (hide_now) also stops the tween.
	root.modulate.a = 0.0
	root.scale = Vector2.ONE * THANKS_POP_SCALE
	var tw := layer.create_tween()
	tw.set_parallel(true)
	tw.tween_property(root, "modulate:a", 1.0, THANKS_POP_S)
	tw.tween_property(root, "scale", Vector2.ONE, THANKS_POP_S) \
		.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.set_parallel(false)
	tw.tween_interval(maxf(dur - THANKS_POP_S - THANKS_FADE_OUT_S, 0.0))
	tw.tween_property(root, "modulate:a", 0.0, THANKS_FADE_OUT_S)

	_log.i("Thanks: %s" % text)
	banner_shown.emit(text)
	# Lifetime from a tree timer, not the tween: an aborted (freed) layer never
	# leaves this coroutine waiting.
	await get_tree().create_timer(dur).timeout
	if is_instance_valid(layer):
		layer.queue_free()
	if _gen == gen:
		_layer = null
		_root = null
		_text = ""
#endregion
