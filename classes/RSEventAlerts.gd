extends Node
class_name RSEventAlerts
## Follow / raid / sub alerts, split out of RSCustom. Created in code under
## Modules by RSMain.start_everything (RS.event_alerts). RSCustom keeps
## forwarders (RS.custom.show_event_alert, RSCustom.EVENT_ALERT_*, ...).

static var _log: TwitchLogger = TwitchLogger.new(&"RSEventAlerts")

# Follow / raid / sub alert (see show_event_alert): a text banner at the top of
# the screen plus the discord notification sound. Independent of the "Names on
# screen" toggle; gated by RS.settings.event_alerts_enabled.
const EVENT_ALERT_GROUP := &"rs_event_alert"
# Node name under RSMain's %sfx: same sound as sfx/discord, but its own player on
# the Notifications bus, so the "Effects volume" slider never quiets it (the
# !d / !discord commands keep sfx/discord, on the Effects bus).
const EVENT_ALERT_SFX := "event_alert"
const EVENT_ALERT_LAYER := 100 # above panels, below JumpscareLayer (128)
const EVENT_ALERT_FONT_SIZE := 64
const EVENT_ALERT_TOP := 80.0
const EVENT_ALERT_SPACING := 90.0
# At most this many alerts are on screen at once. A further alert replaces the
# oldest live one and reuses its slot, so a gift-sub bomb never stacks off-screen.
const EVENT_ALERT_MAX_SLOTS := 4
const EVENT_ALERT_FADE := 0.3
const EVENT_ALERT_HOLD := 3.0
const EVENT_ALERT_COLOR_FOLLOW := Color("00ec4f")
const EVENT_ALERT_COLOR_RAID := Color("ff8c1a")
const EVENT_ALERT_COLOR_SUB := Color("b266ff")

## Times show_event_alert requested its sfx (read by tests/smoke_all.gd).
var event_alert_sfx_plays := 0
var _event_alert_seq := 0


## Alerts currently on screen: in EVENT_ALERT_GROUP and not queued for deletion.
func live_event_alerts() -> Array[Node]:
	var out: Array[Node] = []
	for n in get_tree().get_nodes_in_group(EVENT_ALERT_GROUP):
		if not n.is_queued_for_deletion():
			out.append(n)
	return out


func _event_name(display_name: String, username: String) -> String:
	if not display_name.is_empty(): return display_name
	if not username.is_empty(): return username
	return "Someone"


## On-screen alert for follows, raids and subs: a big outlined Label on its own
## CanvasLayer (group EVENT_ALERT_GROUP, meta "event_kind" = kind), faded in,
## held, faded out and freed. Concurrent alerts stack downwards in at most
## EVENT_ALERT_MAX_SLOTS slots; past that, a new alert replaces the oldest live
## one in its slot. The sfx plays only when no other alert is live. Built with
## RSOnScreen, so it stays click-through (see the rule at the top of RSOnScreen).
## Returns the layer, or null when RS.settings.event_alerts_enabled is off.
func show_event_alert(kind: StringName, text: String, color: Color) -> CanvasLayer:
	# Info logs below trace each step (and every skip) so a missed alert shows
	# where it stopped. They log the alert text (a name), never ids or tokens.
	_log.i("show_event_alert(%s) called: %s" % [kind, text])
	if not RS.settings.event_alerts_enabled:
		_log.i("Event alert (%s) skipped: event_alerts_enabled is off" % kind)
		return null
	var live := live_event_alerts()
	var used_slots := {}
	var oldest: Node = null
	for n in live:
		used_slots[int(n.get_meta("slot", 0))] = true
		if oldest == null or int(n.get_meta("seq", 0)) < int(oldest.get_meta("seq", 0)):
			oldest = n
	var slot: int = -1
	for i in EVENT_ALERT_MAX_SLOTS:
		if not used_slots.has(i):
			slot = i
			break
	if slot == -1: # every slot busy: drop the oldest alert and take its slot
		slot = int(oldest.get_meta("slot", 0))
		_log.i("Event alert (%s): all %d slots busy, evicting the oldest alert from slot %d" % [kind, EVENT_ALERT_MAX_SLOTS, slot])
		oldest.queue_free()
	_event_alert_seq += 1

	var layer := RSOnScreen.make_layer(EVENT_ALERT_LAYER, "EventAlert")
	layer.set_meta("event_kind", kind)
	layer.set_meta("slot", slot)
	layer.set_meta("seq", _event_alert_seq)
	layer.add_to_group(EVENT_ALERT_GROUP)

	# Overlong names get an ellipsis instead of widening the label off-screen.
	var lb := RSOnScreen.make_outlined_label("lb_event_alert", text, EVENT_ALERT_FONT_SIZE,
		color, Color.BLACK, 16, HORIZONTAL_ALIGNMENT_CENTER, TextServer.OVERRUN_TRIM_ELLIPSIS)
	lb.set_anchors_preset(Control.PRESET_TOP_WIDE)
	lb.offset_top = EVENT_ALERT_TOP + slot * EVENT_ALERT_SPACING
	lb.offset_bottom = lb.offset_top + EVENT_ALERT_SPACING
	lb.modulate.a = 0.0
	layer.add_child(lb)
	add_child(layer)
	_log.i("Event alert (%s) banner added in slot %d (%d other live): %s" % [kind, slot, live.size(), text])

	# Fade in, hold, fade out, then free the whole layer.
	RSOnScreen.fade_in_hold_out(lb, EVENT_ALERT_FADE, EVENT_ALERT_HOLD, EVENT_ALERT_FADE, layer)

	# One sound per burst: only an alert that starts while none is live plays it.
	if live.is_empty():
		event_alert_sfx_plays += 1
		RS.play_sfx("", null, PackedStringArray(), EVENT_ALERT_SFX)
		var player := RS.get_node_or_null(NodePath("sfx/" + EVENT_ALERT_SFX)) as AudioStreamPlayer
		_log.i("Event alert (%s) sfx '%s' play called: %s" % [kind, EVENT_ALERT_SFX,
			"player not found" if player == null else "playing=%s" % player.playing])
	else:
		_log.i("Event alert (%s) sfx skipped: %d alert(s) already live" % [kind, live.size()])
	return layer
