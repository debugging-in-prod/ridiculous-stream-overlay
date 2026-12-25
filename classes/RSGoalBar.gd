extends Node
class_name RSGoalBar
## Group goal bar (Feature B4): draws nivek's group goal from the relay's
## "goal" / "goal_unlocked" frames (RSNivekRelay.goal_updated / goal_unlocked):
## title, a progress bar and "current / target". Created in code under Modules
## by RSMain.start_everything (RS.goal_bar), like RSThanks and RSSlots.
##
## Frames are full state, never deltas: the bar draws the latest one. For the
## same goal id a frame with a lower current than the one shown is ignored; a
## different goal id replaces the goal shown with a freshly built bar (empty
## fill, no leftover fade or flash from the old one). "cancelled" hides the bar
## at once. "unlocked" fills the bar, holds it for at least hold_s()
## (UNLOCKED_HOLD_S) and for as long as the unlock effect still plays
## (RSGoalUnlock.is_busy(), at most max_hold_s()), then slowly fades it out
## (FADE_OUT_S) and hides it. Goals are one-and-done: an unlocked goal never
## re-arms; nivek starts the next goal under a new id. A goal
## that finished that way, was cancelled, or was replaced by a new goal while
## unlocked is not brought back by a later frame for it, e.g. nivek's seq-0
## state frame on reconnect. nivek's seq-0 state frame for an unlocked goal the
## bar is not holding (e.g. after an overlay restart within nivek's 10 minute
## GoalStateUnlockedWindow) is stored and finishes that goal, but is never
## drawn: a completed bar only shows as the continuation of its unlock (issue
## #59). The same goes for a replayed unlocked frame (goal / goal_unlocked, not
## stale) for a goal this run never saw on a live or seq-0 frame (e.g. right
## after a restart): stored and finished, never drawn, no hold, no moment. A goal
## this run did see (live or seq-0) before a reconnect still shows its replayed
## unlock (drawn and held, no unlock moment). Replayed frames never mark a goal
## as seen. Active goals are drawn either way.
## The bar never shows before the first goal frame (no empty frame).
## A replayed frame older than REPLAY_STALE_S is stored but never drawn (no
## hold, no moment) and hides whatever the bar showed; an unlocked one is also
## finished. A later live or seq-0 frame for an active goal draws it as usual.
##
## The unlock moment (flash + "UNLOCKED!", emits unlock_moment) plays once per
## goal id, only for a live goal_unlocked that is not older than
## UNLOCK_STALE_S, while the goal is on screen. Visual only: no sound, and no
## effect runs here (RSGoalUnlock listens to unlock_moment and runs the unlock
## effects and the thank-you banner through the effect registry). Not an
## RSEffects entry or queue: the bar is state, not an event to serialise.
##
## Off (RSSettings.goal_bar_enabled): nothing is drawn and no unlock moment
## plays, but frames still update the stored state, so turning it back on shows
## the latest goal if it is still active.
## Region: its own CanvasLayer (GOAL_LAYER) at a preset from region(), clear of
## the event alerts, the slots corner and the thanks banner. Built with
## RSOnScreen, so it stays click-through.
## Title and reward edited in the config window (RSGoalStore) replace nivek's for
## that goal.

static var _log: RSLog = RSLog.new(&"RSGoalBar")

## A live unlock moment played for this goal (RSGoalUnlock hooks effects here).
## effect_key is the goal's effect_key from nivek ("" when none).
signal unlock_moment(effect_key: String)

## Position presets (RSSettings.goal_bar_position). Unknown values fall back to
## PRESET_TOP_LEFT.
const PRESET_TOP_LEFT := "top_left"
const PRESET_MID_LEFT := "mid_left"
const PRESETS: Array[String] = [PRESET_TOP_LEFT, PRESET_MID_LEFT]

const STATUS_ACTIVE := "active"
const STATUS_UNLOCKED := "unlocked"
const STATUS_CANCELLED := "cancelled"

const GOAL_GROUP := &"rs_goal_bar"
# Persistent HUD: below every transient effect (event alerts 100, cheerleaders
# 101, slots 102, thanks 103, JumpscareLayer 128).
const GOAL_LAYER := 99
## Box width: this share of the viewport within these bounds (720 px at 1080p,
## 480 at 720p, where the slots glow starts at x 512); less on viewports too
## narrow for the minimum.
const GOAL_W_SHARE := 0.375
const GOAL_W_MIN := 460.0
const GOAL_W_MAX := 960.0
## Box height per preset: all the room between the top edge, the event alert band
## and the thanks banner at 720p.
const GOAL_H_TOP := 76.0
const GOAL_H_MID := 92.0
## Gap to the left edge.
const GOAL_MARGIN := 24.0
## top_left: above the event alert band (which starts at y 80).
const GOAL_TOP := 4.0
## mid_left: 16 px below the event alert band (y 80..440); ends at y 548,
## above the thanks banner (y 552 at 720p, 912 at 1080p).
const GOAL_MID_TOP := 456.0
## Inside the box (_place): the title row takes this share of the height, the bar
## the rest, GOAL_PAD from the edges with a GOAL_BORDER frame. Fonts follow the
## row heights.
const TITLE_SHARE := 0.42
const GOAL_PAD := 4.0
const GOAL_BORDER := 3.0
const PERCENT_W := 90.0
const TITLE_FONT_SHARE := 0.8
const VALUE_FONT_SHARE := 0.76
const GOAL_FONT: Font = preload("res://ui/fonts/rubik/Rubik-Bold.ttf")
const TITLE_MAX := 40
const TITLE_FALLBACK := "Goal"
const BACKDROP_COLOR := Color(0.0, 0.0, 0.0, 0.7)
const BORDER_COLOR := Color.WHITE
const TRACK_COLOR := Color("10141c")
const FILL_COLOR := Color("1e96f0")
const PERCENT_COLOR := Color("ffd23f")
const FILL_UNLOCKED_COLOR := Color("ffd23f")
const FLASH_COLOR := Color(1.0, 1.0, 1.0, 0.0)
const UNLOCKED_TEXT := "UNLOCKED!"
const FILL_TWEEN_S := 0.6
const FADE_IN_S := 0.25
## Fade-out of the completed bar once its unlocked hold is over (sine ease
## in-out). Slow on purpose (Kevin's call), so the bar leaves gently.
const FADE_OUT_S := 2.0
const FLASH_S := 0.6
const PULSE_SCALE := 1.08
## Seconds an unlocked goal stays on screen at least before it fades out (also
## when no unlock effect runs). Longer while the unlock effect still plays.
const UNLOCKED_HOLD_S := 6.0
## Upper bound for the unlocked hold while waiting for the unlock effect: the
## worst case of RSGoalUnlock's queue, one running chaos bundle plus QUEUE_CAP
## waiting ones, each up to its watchdog, with the gap between them:
## (QUEUE_CAP + 1) * (CHAOS_S + WATCHDOG_MARGIN_S) + QUEUE_CAP * QUEUE_GAP_S
## = 3 * (16 + 5) + 2 * 0.5 = 64 s. A plain literal (RSGoalUnlock already
## references RSGoalBar); smoke check goal_bar_hold_cap keeps it in step.
const UNLOCKED_MAX_HOLD_S := 64.0
## How often the unlocked hold checks whether the unlock effect is over.
const EFFECT_POLL_S := 0.25
## A goal_unlocked whose server ts is older than this plays no unlock moment.
const UNLOCK_STALE_S := 120.0
## A replayed goal frame whose server ts is older than this is stored but never
## drawn (matches nivek's GoalStateUnlockedWindow: nivek's seq-0 state frame
## after ready covers any goal that is active or unlocked within it).
const REPLAY_STALE_S := 600.0
const PREVIEW_ID := -1

## Bars built, goal frames accepted, frames ignored (lower current for the
## same goal, or a finished goal), unlock moments played, frames accepted
## while the bar is off (state stored, nothing drawn), and stale replayed
## frames (older than REPLAY_STALE_S: state stored, nothing drawn; counted
## here, not in suppressed).
var shown := 0
var updates := 0
var ignored := 0
var unlock_moments := 0
var suppressed := 0
var stale_replays := 0
## nivek seq-0 state frames for an unlocked goal the bar was not holding:
## stored and finished, never drawn (no completed bar after a restart).
var state_unlocked_skipped := 0
## Replayed (not stale) unlocked frames for a goal this run never saw live or on
## a seq-0 frame: stored and finished, never drawn (no completed bar after a
## restart).
var replay_unlocked_skipped := 0
## Tests only: > 0 replaces UNLOCKED_HOLD_S.
var hold_override := 0.0

var _goal: Dictionary = {}
# The stored goal came from a stale replayed frame: apply_settings does not
# draw it. Cleared by the next accepted frame.
var _goal_stale := false
# Goal ids that finished (unlocked and faded out, or cancelled): later frames
# for them are ignored.
var _finished_ids: Dictionary = {}
# Goal ids this run accepted a live or seq-0 state frame for (never set by a
# replayed frame). A replayed unlock for a goal not in here is not drawn.
var _seen_ids := {}
# Goal ids whose goal_unlocked was consumed (moment played or skipped).
var _unlock_seen: Dictionary = {}
# Goal id whose unlock moment played (its value text reads UNLOCKED_TEXT).
var _played_id := PREVIEW_ID - 1
# Goal id whose unlocked hold is running; bumping _hold_gen cancels it.
var _holding_id := PREVIEW_ID - 1
var _hold_gen := 0
var _layer: CanvasLayer
var _root: Control
var _backdrop: ColorRect
var _border: ColorRect
var _track: ColorRect
var _fill: ColorRect
var _flash: ColorRect
var _lb_title: Label
var _lb_percent: Label
var _lb_value: Label
var _fill_tween: Tween
# The completed bar's fade-out (_hold_then_hide); null when no fade runs.
var _fade_tween: Tween


func start() -> void:
	if RS.nivek_relay:
		RS.nivek_relay.goal_updated.connect(on_goal_updated)
		RS.nivek_relay.goal_unlocked.connect(on_goal_unlocked)
	RS.goal_store.changed.connect(_on_goal_store_changed)
	get_viewport().size_changed.connect(_relayout)
	_log.i("Started (enabled=%s position=%s)" % [RS.settings.goal_bar_enabled, preset_or_default(RS.settings.goal_bar_position)])


#region Public API
## RSNivekRelay.goal_updated: one goal state frame (RSNivekRelay.goal_parse
## shape).
func on_goal_updated(data: Dictionary, meta: Dictionary) -> void:
	_apply(data, meta, false)


## RSNivekRelay.goal_unlocked: applies the state, then plays the unlock moment
## once per goal id if the frame is live, fresh and the goal is on screen.
func on_goal_unlocked(data: Dictionary, meta: Dictionary) -> void:
	_apply(data, meta, false)
	var id := int(data.get("id", 0))
	if _unlock_seen.has(id):
		_log.i("Goal %d: duplicate goal_unlocked, no second unlock moment" % id)
		return
	_unlock_seen[id] = true
	var reason := ""
	var ts := float(meta.get("ts", -1.0))
	if bool(meta.get("replay", false)):
		reason = "replayed"
	elif ts > 0.0 and Time.get_unix_time_from_system() - ts > UNLOCK_STALE_S:
		reason = "older than %.0f s" % UNLOCK_STALE_S
	elif not RS.settings.goal_bar_enabled:
		reason = "goal bar off"
	elif not is_showing() or current_goal_id() != id:
		reason = "not on screen"
	if not reason.is_empty():
		_log.i("Goal %d unlocked (%s), no unlock moment" % [id, reason])
		return
	# The stored goal's key: the edited reward, if any.
	_play_unlock_moment(str(_goal.get("effect_key", "")))


## Screenshot / test helper: shows a goal even when the bar is off. Uses goal
## id PREVIEW_ID, so a real goal frame replaces it.
func preview(title: String = "Community goal", current: int = 250, target: int = 1000, status: String = STATUS_ACTIVE) -> bool:
	var data := {"id": PREVIEW_ID, "title": title, "current": current, "target": target, "status": status, "effect_key": ""}
	return _apply(data, {"replay": false, "seq": 0, "id": "", "ts": -1.0}, true)


## Re-reads RSSettings.goal_bar_enabled after the config toggle: off hides the
## bar (and cancels a running hold); on redraws the stored goal if it is
## still active.
func apply_settings() -> void:
	if not RS.settings.goal_bar_enabled:
		_cancel_hold()
		hide_now()
		return
	if not is_showing() and not _goal.is_empty() and str(_goal["status"]) == STATUS_ACTIVE \
			and not _finished_ids.has(current_goal_id()) and not _goal_stale:
		_draw(false)


## True for a replayed frame (meta.replay) whose server ts (meta.ts, unix
## seconds) is older than REPLAY_STALE_S. No ts (-1 or <= 0) is never stale;
## live and seq-0 frames (replay false) never are.
static func is_stale_replay(meta: Dictionary) -> bool:
	var ts := float(meta.get("ts", -1.0))
	return bool(meta.get("replay", false)) and ts > 0.0 \
		and Time.get_unix_time_from_system() - ts > REPLAY_STALE_S


## True for nivek's post-ready state frame: not replayed and no log position
## (seq 0, id "goal_state:<id>:<current>"). Live sequenced frames have seq > 0.
static func is_state_frame(meta: Dictionary) -> bool:
	return not bool(meta.get("replay", false)) and int(meta.get("seq", 0)) <= 0


## Sets RS.settings.goal_bar_position (unknown -> top_left) and moves the bar
## if it is showing. Does not mark settings dirty: the config panel does that.
func set_position_preset(preset: String) -> void:
	RS.settings.goal_bar_position = preset_or_default(preset)
	_relayout()


func is_showing() -> bool:
	return is_instance_valid(_layer) and not _layer.is_queued_for_deletion()


## A copy of the stored goal (the last accepted frame, goal_parse shape incl.
## an optional top_contributor; raw title), {} before the first frame. Read by
## RSGoalUnlock inside its unlock_moment handler, which runs synchronously from
## on_goal_unlocked, so it is the unlocked frame.
func current_goal() -> Dictionary:
	return _goal.duplicate(true)


## The stored goal (the last accepted frame), shown or not. Title is cleaned.
func current_goal_id() -> int:
	return int(_goal.get("id", 0))


func current_title() -> String:
	return clean_title(str(_goal.get("title", ""))) if not _goal.is_empty() else ""


func current_value() -> int:
	return int(_goal.get("current", 0))


func current_target() -> int:
	return int(_goal.get("target", 0))


## current / target clamped to 0..1 (the value the fill tweens to).
func progress_ratio() -> float:
	var t := current_target()
	return clampf(float(current_value()) / float(t), 0.0, 1.0) if t > 0 else 0.0


func is_unlocked() -> bool:
	return str(_goal.get("status", "")) == STATUS_UNLOCKED


## Text on the bar ("250 / 1000" or UNLOCKED_TEXT), "" when hidden.
func value_text() -> String:
	return _lb_value.text if is_showing() and is_instance_valid(_lb_value) else ""


## Where the bar goes now (current preset, current viewport).
func current_region() -> Rect2:
	return region(preset_or_default(RS.settings.goal_bar_position), get_viewport().get_visible_rect().size)


## Seconds an unlocked goal stays up at least: hold_override, else
## UNLOCKED_HOLD_S.
func hold_s() -> float:
	return hold_override if hold_override > 0.0 else UNLOCKED_HOLD_S


## Seconds an unlocked goal stays up at most while the unlock effect plays.
func max_hold_s() -> float:
	return maxf(hold_s(), UNLOCKED_MAX_HOLD_S)


## True while RSGoalUnlock plays (or queues) an unlock effect: the unlocked bar
## stays up until it is over, so the celebration is not cut short.
func unlock_effect_busy() -> bool:
	return is_instance_valid(RS.goal_unlock) and RS.goal_unlock.is_busy()


## Removes the bar from the screen (the stored goal is kept).
func hide_now() -> void:
	if _fill_tween != null and _fill_tween.is_valid():
		_fill_tween.kill()
	_fill_tween = null
	if _fade_tween != null and _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = null
	if is_instance_valid(_layer):
		_layer.queue_free()
	_layer = null
	_root = null
	_backdrop = null
	_border = null
	_track = null
	_fill = null
	_flash = null
	_lb_title = null
	_lb_percent = null
	_lb_value = null
#endregion


#region Layout (static, testable without a tree)
## Title for the bar: RSSlots.slots_clean_text cut to TITLE_MAX;
## TITLE_FALLBACK when empty.
static func clean_title(raw: String) -> String:
	var t := RSSlots.slots_clean_text(raw, TITLE_MAX)
	return TITLE_FALLBACK if t.is_empty() else t


static func preset_or_default(preset: String) -> String:
	return preset if PRESETS.has(preset) else PRESET_TOP_LEFT


## The bar box for a viewport of size vp: GOAL_W_SHARE of its width (GOAL_W_MIN to
## GOAL_W_MAX, capped to the viewport minus both margins), GOAL_MARGIN from the
## left edge; y GOAL_TOP (top_left) or GOAL_MID_TOP (mid_left, pulled up on very
## short viewports). 1920x1080: top_left (24, 4, 720, 76), mid_left
## (24, 456, 720, 92); 1280x720: the same at 480 wide. Clear of the event alerts
## (y 80..440), the slots glow (x >= 1152 at 1080p, x >= 512 at 720p,
## y 0..345.6) and the thanks banner (y >= 912 at 1080p, y >= 552 at 720p).
static func region(preset: String, vp: Vector2) -> Rect2:
	var w := minf(clampf(vp.x * GOAL_W_SHARE, GOAL_W_MIN, GOAL_W_MAX), maxf(vp.x - 2.0 * GOAL_MARGIN, 0.0))
	if preset_or_default(preset) == PRESET_MID_LEFT:
		var y := minf(GOAL_MID_TOP, maxf(vp.y - GOAL_H_MID - GOAL_MARGIN, 0.0))
		return Rect2(GOAL_MARGIN, y, w, GOAL_H_MID)
	return Rect2(GOAL_MARGIN, GOAL_TOP, w, GOAL_H_TOP)
#endregion


#region State and drawing
# Applies one normalised goal frame. force (preview) draws even when the bar is
# off. True if the frame was accepted.
func _apply(data: Dictionary, meta: Dictionary, force: bool) -> bool:
	var id := int(data.get("id", 0))
	var current := maxi(int(data.get("current", 0)), 0)
	var target := int(data.get("target", 0))
	var status := str(data.get("status", ""))
	if target <= 0 or not RSNivekRelay.GOAL_STATUSES.has(status):
		ignored += 1
		_log.w("Goal %d: unusable frame (target %d, status '%s'), ignored" % [id, target, status])
		return false
	var same := not _goal.is_empty() and current_goal_id() == id
	if same and current < current_value():
		ignored += 1
		_log.i("Goal %d: frame with current %d below the shown %d, ignored" % [id, current, current_value()])
		return false
	if _finished_ids.has(id):
		ignored += 1
		_log.i("Goal %d already finished, frame ignored" % id)
		return false
	# A new goal replaces an unlocked one: the completed goal is done for good,
	# so no later frame for it (replay, state frame) can bring its bar back.
	if not same and not _goal.is_empty() and is_unlocked() and current_goal_id() != PREVIEW_ID:
		_finished_ids[current_goal_id()] = true
		_log.i("Goal %d (unlocked) replaced by goal %d, finished" % [current_goal_id(), id])
	_goal = {"id": id, "title": RS.goal_store.title_for(id, str(data.get("title", ""))),
		"current": current, "target": target, "status": status,
		"effect_key": RS.goal_store.effect_key_for(id, str(data.get("effect_key", "")))}
	# Optional, goal_unlocked frames from newer nivek only (RSNivekRelay
	# .top_contributor_parse); read by RSGoalUnlock through current_goal().
	if data.get("top_contributor") is Dictionary:
		_goal["top_contributor"] = (data["top_contributor"] as Dictionary).duplicate()
	_goal_stale = false
	updates += 1
	var replay := bool(meta.get("replay", false))
	if not replay:
		# Live or seq-0 frame: this run has seen the goal, so a later replayed
		# unlock for it (after a reconnect) is drawn. Replays never count.
		_seen_ids[id] = true
	_log.i("Goal %d '%s': %d / %d (%s)" % [id, current_title(), current, target, status])
	if status == STATUS_CANCELLED:
		_finished_ids[id] = true
		_cancel_hold()
		hide_now()
		_log.i("Goal %d cancelled, bar hidden" % id)
		return true
	if not force and is_stale_replay(meta):
		# Stored, never drawn: nivek's seq-0 state frame after ready redraws the
		# goal if it is still active. Whatever the bar shows is older than this
		# frame (replays come after the cursor), so it goes too.
		stale_replays += 1
		_goal_stale = true
		if status == STATUS_UNLOCKED:
			# Done long ago: no hold, and no late pop-up for it.
			_finished_ids[id] = true
		_cancel_hold()
		hide_now()
		_log.i("Goal %d: replayed frame older than %.0f s, state stored, not drawn" % [id, REPLAY_STALE_S])
		return true
	var state_frame := is_state_frame(meta)
	if not force and status == STATUS_UNLOCKED and _holding_id != id \
			and (state_frame or (replay and not _seen_ids.has(id))):
		# nivek's seq-0 state frame (sent after every ready) still names a goal
		# for 10 minutes after it unlocked. Unless the bar is holding that
		# unlock right now, the completed goal is not drawn again (e.g. after an
		# overlay restart, which forgets _finished_ids): done, hidden, stored.
		# Same for a replayed unlock (younger than REPLAY_STALE_S) of a goal this
		# run never saw live or on a seq-0 frame: its unlock happened while the
		# overlay was not there to show it, so no late completed bar either.
		if state_frame:
			state_unlocked_skipped += 1
			_log.i("Goal %d: state frame for an unlocked goal not on screen, finished, not drawn" % id)
		else:
			replay_unlocked_skipped += 1
			_log.i("Goal %d: replayed unlock for a goal this run never saw, finished, not drawn" % id)
		_finished_ids[id] = true
		_cancel_hold()
		hide_now()
		return true
	if not force and not RS.settings.goal_bar_enabled:
		suppressed += 1
		if status == STATUS_UNLOCKED:
			# Never pops up late, done, when the bar is turned back on.
			_finished_ids[id] = true
		return true
	if not same:
		_cancel_hold()
	_draw(same)
	if status == STATUS_UNLOCKED and _holding_id != id:
		_hold_then_hide(id)
	return true


# A title or reward edited in the config window reaches the goal shown at once.
func _on_goal_store_changed() -> void:
	var store: RSGoalStore = RS.goal_store
	if _goal.is_empty() or not store.has_goal() or store.goal_id() != current_goal_id():
		return
	_goal["title"] = store.title()
	_goal["effect_key"] = store.effect_key()
	if is_showing():
		_lb_title.text = current_title()


# Builds the bar if needed and moves it to the stored goal. A new goal (not
# same) gets a freshly built bar (no fade-out, flash or pulse of the previous
# goal carries over) whose fill starts from empty; the fill always tweens.
func _draw(same: bool) -> void:
	if not is_showing() or not same:
		_build() # hide_now drops a running fade-out with the old bar
		same = false
	else:
		_stop_fade_out()
	var id := current_goal_id()
	_lb_title.text = current_title()
	var unlocked := is_unlocked()
	_lb_value.text = UNLOCKED_TEXT if unlocked and _played_id == id \
		else "%d / %d" % [current_value(), current_target()]
	_lb_percent.text = "%d%%" % floori(progress_ratio() * 100.0)
	_fill.color = FILL_UNLOCKED_COLOR if unlocked else FILL_COLOR
	if not same:
		_fill.size.x = 0.0
	if _fill_tween != null and _fill_tween.is_valid():
		_fill_tween.kill()
	_fill_tween = _layer.create_tween()
	_fill_tween.tween_property(_fill, "size:x", _track.size.x * progress_ratio(), FILL_TWEEN_S) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)


func _build() -> void:
	hide_now()
	var layer := RSOnScreen.make_layer(GOAL_LAYER, "GoalBarLayer")
	layer.add_to_group(GOAL_GROUP)

	var root := Control.new()
	root.name = "goal_root"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE

	var backdrop := _make_rect("goal_backdrop", BACKDROP_COLOR)
	root.add_child(backdrop)
	var lb_title := _make_label("lb_goal_title", Color.WHITE, HORIZONTAL_ALIGNMENT_LEFT, TextServer.OVERRUN_TRIM_ELLIPSIS)
	lb_title.clip_text = true
	root.add_child(lb_title)
	var lb_percent := _make_label("lb_goal_percent", PERCENT_COLOR, HORIZONTAL_ALIGNMENT_RIGHT)
	root.add_child(lb_percent)

	var border := _make_rect("goal_border", BORDER_COLOR)
	root.add_child(border)
	var track := _make_rect("goal_track", TRACK_COLOR)
	root.add_child(track)
	var fill := _make_rect("goal_fill", FILL_COLOR)
	track.add_child(fill)
	var flash := _make_rect("goal_flash", FLASH_COLOR)
	track.add_child(flash)
	var lb_value := _make_label("lb_goal_value", Color.WHITE, HORIZONTAL_ALIGNMENT_CENTER)
	track.add_child(lb_value)

	layer.add_child(root)
	add_child(layer)
	_layer = layer
	_root = root
	_backdrop = backdrop
	_border = border
	_track = track
	_fill = fill
	_flash = flash
	_lb_title = lb_title
	_lb_percent = lb_percent
	_lb_value = lb_value
	_place(current_region())
	shown += 1
	root.modulate.a = 0.0
	layer.create_tween().tween_property(root, "modulate:a", 1.0, FADE_IN_S)


# Positions and sizes every part (and its font) for the box r. The fill's width is
# left to the caller.
func _place(r: Rect2) -> void:
	_root.position = r.position
	_root.size = r.size
	_root.pivot_offset = r.size / 2.0
	_backdrop.size = r.size
	var title_h := roundf(r.size.y * TITLE_SHARE)
	var inner_w := r.size.x - 2.0 * GOAL_PAD
	for lb: Label in [_lb_title, _lb_percent]:
		lb.add_theme_font_size_override("font_size", int(title_h * TITLE_FONT_SHARE))
	_lb_title.position = Vector2(2.0 * GOAL_PAD, 0.0)
	_lb_title.size = Vector2(inner_w - PERCENT_W - 2.0 * GOAL_PAD, title_h)
	_lb_percent.position = Vector2(r.size.x - 2.0 * GOAL_PAD - PERCENT_W, 0.0)
	_lb_percent.size = Vector2(PERCENT_W, title_h)
	_border.position = Vector2(GOAL_PAD, title_h)
	_border.size = Vector2(inner_w, r.size.y - title_h - GOAL_PAD)
	_track.position = _border.position + Vector2.ONE * GOAL_BORDER
	_track.size = _border.size - Vector2.ONE * 2.0 * GOAL_BORDER
	_fill.size.y = _track.size.y
	_flash.size = _track.size
	_lb_value.add_theme_font_size_override("font_size", int(_track.size.y * VALUE_FONT_SHARE))
	_lb_value.size = _track.size


# A bold outlined label; _place sets its font size.
static func _make_label(label_name: String, color: Color, h_align: HorizontalAlignment,
		overrun: TextServer.OverrunBehavior = TextServer.OVERRUN_NO_TRIMMING) -> Label:
	var lb := RSOnScreen.make_outlined_label(label_name, "", 16, color, Color.BLACK, 10, h_align, overrun)
	lb.add_theme_font_override("font", GOAL_FONT)
	lb.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	return lb


static func _make_rect(rect_name: String, color: Color) -> ColorRect:
	var rect := ColorRect.new()
	rect.name = rect_name
	rect.color = color
	# ColorRect defaults to MOUSE_FILTER_STOP: keep the overlay click-through.
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	return rect


# Viewport resize or a new preset: moves and resizes the bar if it is showing.
func _relayout() -> void:
	if not is_showing() or not is_instance_valid(_root):
		return
	_place(current_region())
	if _fill_tween != null and _fill_tween.is_valid():
		_fill_tween.kill()
	_fill.size.x = _track.size.x * progress_ratio()


func _play_unlock_moment(effect_key: String) -> void:
	var id := current_goal_id()
	unlock_moments += 1
	_played_id = id
	_stop_fade_out()
	_lb_value.text = UNLOCKED_TEXT
	_fill.color = FILL_UNLOCKED_COLOR
	# Flash over the bar and a quick pulse of the whole box. Bound to the layer,
	# so hide_now stops it.
	var tw := _layer.create_tween()
	tw.set_parallel(true)
	tw.tween_property(_flash, "color:a", 0.85, FLASH_S * 0.3)
	tw.tween_property(_root, "scale", Vector2.ONE * PULSE_SCALE, FLASH_S * 0.3) \
		.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
	tw.chain().tween_property(_flash, "color:a", 0.0, FLASH_S * 0.7)
	tw.tween_property(_root, "scale", Vector2.ONE, FLASH_S * 0.7)
	_log.i("Goal %d UNLOCKED (effect_key '%s')" % [id, effect_key])
	unlock_moment.emit(effect_key)


# Cancels a running fade-out and puts the bar back at full opacity, so an
# update or unlock that reaches the shown bar is never left half see-through.
# Its pending hide in _hold_then_hide sees _fade_tween changed and stays off.
func _stop_fade_out() -> void:
	if _fade_tween == null:
		return
	if _fade_tween.is_valid():
		_fade_tween.kill()
	_fade_tween = null
	if is_instance_valid(_root):
		_root.modulate.a = 1.0


func _cancel_hold() -> void:
	_hold_gen += 1
	_holding_id = PREVIEW_ID - 1


# Unlocked: keep the full bar up for hold_s() and then for as long as the
# unlock effect still plays (capped at max_hold_s()), then fade it out slowly
# (FADE_OUT_S) and hide it. Tree timers, not tweens, so a bar freed early never
# leaves this waiting. A new goal or a cancel bumps _hold_gen and ends this
# quietly; _stop_fade_out (update or unlock reaching the bar) keeps it shown.
func _hold_then_hide(id: int) -> void:
	_hold_gen += 1
	var gen := _hold_gen
	_holding_id = id
	var t0 := Time.get_ticks_msec()
	await get_tree().create_timer(hold_s()).timeout
	if gen != _hold_gen:
		return
	while unlock_effect_busy() and float(Time.get_ticks_msec() - t0) / 1000.0 < max_hold_s():
		await get_tree().create_timer(EFFECT_POLL_S).timeout
		if gen != _hold_gen:
			return
	_finished_ids[id] = true
	_holding_id = PREVIEW_ID - 1
	if not is_showing():
		return
	var layer := _layer
	var fade := layer.create_tween()
	fade.tween_property(_root, "modulate:a", 0.0, FADE_OUT_S) \
		.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
	_fade_tween = fade
	await get_tree().create_timer(FADE_OUT_S).timeout
	if gen == _hold_gen and _layer == layer and _fade_tween == fade:
		hide_now()
		_log.i("Goal %d: unlocked hold over, bar hidden" % id)
#endregion
