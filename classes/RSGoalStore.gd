extends RefCounted
class_name RSGoalStore
## The group goal as this overlay last knew it, kept on disk so the config window
## can show and edit it while the overlay is not live (RS.goal_store, created and
## loaded by RSMain.start_everything): title, progress, target, status, reward
## (effect_key), who contributed, and the streamer's own title / reward.
##
## nivek owns the goal and its progress. This is a copy of its frames
## (RSNivekRelay.goal_frame, connected in start() with the other sources), so a
## goal changed by !goal in chat arrives here like any other.
##
## Edits: nivek has no call to change a running goal, so an edited title or reward
## is kept here, for that goal id only, and replaces nivek's on this overlay
## (RSGoalBar asks title_for / effect_key_for). !goal in chat keeps nivek's. A new
## goal drops the edits and the contributors.
##
## Contributors: goal frames don't name anyone. nivek logs the Bits event and the
## goal frame it caused with consecutive seqs, so a cheer, Power-up or Extension
## purchase is credited when the very next frame raises the goal by exactly its
## Bits. Replayed frames count too, and a re-sent one doesn't count twice
## (current no longer rises). Bits that can't be matched (e.g. !goal add, or Bits
## from before this file existed) are unattributed_bits().
##
## Stored as JSON in user://goal_state.json, next to the paid ledger and written
## the same way (RSPaidLedger.write_file), never in settings.tres. No file (every
## install from before it existed) reads as no goal; missing or unusable fields
## are skipped.
##
## Format (version 1):
##   {"version": 1,
##    "goal": {"id", "title", "current", "target", "status", "effect_key"},
##    "edits": {"title"?, "effect_key"?},
##    "contributors": {"<user id>" | "login:<login>" | "anonymous": {"name", "bits"}}}

static var _log: RSLog = RSLog.new(&"RSGoalStore")

## The stored goal, an edit or the contributors changed.
signal changed

const PATH := "user://goal_state.json"
const TMP_PATH := "user://goal_state.json.tmp"
const VERSION := 1
## nivek's own limit for a goal title.
const TITLE_MAX := 100
const ANONYMOUS_KEY := "anonymous"

## Where the state is kept (tests use their own files).
var path := PATH
var tmp_path := TMP_PATH

# nivek's goal ({} = none yet), as in the file.
var _goal: Dictionary = {}
var _edits: Dictionary = {}
var _contributors: Dictionary = {}
# The last Bits event {seq, key, name, bits}, until the next goal frame.
var _pending: Dictionary = {}
# An unreadable file could not be moved aside: never write over it.
var _save_blocked := false


func start(relay: RSNivekRelay) -> void:
	relay.cheered.connect(on_bits)
	relay.power_up_redeemed.connect(on_bits)
	relay.extension_interaction.connect(on_bits)
	relay.goal_frame.connect(on_goal_frame)


#region Relay
## A cheer, Power-up or Extension purchase: remembered until the goal frame after it.
func on_bits(data: RSTwitchEventData) -> void:
	_pending = {}
	if data.bits <= 0 or data.relay_seq <= 0:
		return
	var who := data.display_name if not data.display_name.is_empty() else data.username
	var key := ANONYMOUS_KEY
	if not data.is_anonymous:
		if data.user_id != 0:
			key = str(data.user_id)
		elif not data.username.is_empty():
			key = "login:" + data.username.to_lower()
	if key == ANONYMOUS_KEY:
		who = RSThanks.ANONYMOUS
	_pending = {"seq": data.relay_seq, "key": key, "name": who, "bits": data.bits}


## Every valid goal / goal_unlocked frame (RSNivekRelay.goal_frame), replayed ones
## included. Ignored: a lower current, "active" for a goal that already ended, and
## a replayed frame of a goal older than the stored one.
func on_goal_frame(data: Dictionary, meta: Dictionary) -> void:
	var bits_event := _pending
	_pending = {}
	var id := int(data["id"])
	var current := int(data["current"])
	var new_status := str(data["status"])
	var same := has_goal() and id == goal_id()
	if same:
		if current < current_value() or (not is_active() and new_status == RSGoalBar.STATUS_ACTIVE):
			return
	elif has_goal() and bool(meta.get("replay", false)) and id < goal_id():
		return
	var gained := current - (current_value() if same else 0)
	var credit := not bits_event.is_empty() and int(meta.get("seq", 0)) == int(bits_event["seq"]) + 1 \
		and new_status != RSGoalBar.STATUS_CANCELLED
	if credit:
		var bits := int(bits_event["bits"])
		# First frame of a goal not stored yet: what it had before is unknown.
		credit = gained == bits if same else gained >= bits
	var goal := {"id": id, "title": str(data["title"]), "current": current, "target": int(data["target"]),
		"status": new_status, "effect_key": str(data["effect_key"])}
	if same and goal == _goal and not credit:
		return
	if not same:
		_edits = {}
		_contributors = {}
	_goal = goal
	if credit:
		_credit(bits_event)
	save_state()
	changed.emit()


func _credit(bits_event: Dictionary) -> void:
	var key: String = bits_event["key"]
	var had: Dictionary = _contributors.get(key, {})
	var who: String = bits_event["name"]
	if who.is_empty():
		who = str(had.get("name", ""))
	_contributors[key] = {"name": who, "bits": int(had.get("bits", 0)) + int(bits_event["bits"])}
#endregion


#region Reading
func has_goal() -> bool:
	return not _goal.is_empty()


func goal_id() -> int:
	return int(_goal.get("id", 0))


func current_value() -> int:
	return int(_goal.get("current", 0))


func target() -> int:
	return int(_goal.get("target", 0))


func status() -> String:
	return str(_goal.get("status", ""))


func is_active() -> bool:
	return status() == RSGoalBar.STATUS_ACTIVE


## Title in effect (raw, clean it for display): the edited one, else nivek's.
func title() -> String:
	return str(_edits.get("title", _goal.get("title", "")))


## Reward in effect: the edited effect_key, else nivek's.
func effect_key() -> String:
	return str(_edits.get("effect_key", _goal.get("effect_key", "")))


## The title / effect_key to use for goal `id`: this store's when it holds that
## goal, else `fallback`.
func title_for(id: int, fallback: String) -> String:
	return title() if has_goal() and id == goal_id() and _edits.has("title") else fallback


func effect_key_for(id: int, fallback: String) -> String:
	return effect_key() if has_goal() and id == goal_id() and _edits.has("effect_key") else fallback


## [{name: String (cleaned), bits: int}], most Bits first.
func contributors() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for key: String in _contributors:
		var c: Dictionary = _contributors[key]
		out.append({"name": RSThanks.clean_name(str(c["name"])), "bits": int(c["bits"])})
	out.sort_custom(func(a: Dictionary, b: Dictionary) -> bool:
		if a["bits"] != b["bits"]:
			return a["bits"] > b["bits"]
		return str(a["name"]).naturalnocasecmp_to(str(b["name"])) < 0)
	return out


## Bits of the goal that no contributor is known for.
func unattributed_bits() -> int:
	var known := 0
	for key: String in _contributors:
		known += int(_contributors[key]["bits"])
	return maxi(current_value() - known, 0)
#endregion


## Sets the active goal's title and reward on this overlay and saves them. A blank
## title, or a value equal to nivek's, goes back to nivek's. False when there is no
## active goal or the file could not be written (the edit then lasts until quit).
func edit(new_title: String, new_effect_key: String) -> bool:
	if not is_active():
		return false
	var edits := {}
	var t := RSSlots.slots_clean_text(new_title, TITLE_MAX)
	if not t.is_empty() and t != RSSlots.slots_clean_text(str(_goal["title"]), TITLE_MAX):
		edits["title"] = t
	if new_effect_key != str(_goal["effect_key"]):
		edits["effect_key"] = new_effect_key
	_edits = edits
	var saved := save_state()
	_log.i("Goal %d edited here (%s)" % [goal_id(), ", ".join(PackedStringArray(edits.keys()))])
	changed.emit()
	return saved


#region File
## Reads the file (launch). Opens nothing else and writes nothing.
func load_state() -> void:
	_goal = {}
	_edits = {}
	_contributors = {}
	_pending = {}
	_save_blocked = false
	# A complete tmp is the newest write whose rename never happened.
	var d: Variant = RSPaidLedger.parse_file(tmp_path)
	if d == null and FileAccess.file_exists(path):
		d = RSPaidLedger.parse_file(path)
		if d == null:
			_save_blocked = RSPaidLedger.preserve_bad_file(path).is_empty()
			_log.w("%s is unreadable, starting without a goal" % path)
	if d != null:
		_read(d)
	changed.emit()


func _read(d: Dictionary) -> void:
	# Same checks as a frame from nivek.
	_goal = RSNivekRelay.goal_parse(d.get("goal"))
	if _goal.is_empty():
		return
	var edits_v: Variant = d.get("edits")
	if edits_v is Dictionary:
		for key: String in ["title", "effect_key"]:
			if (edits_v as Dictionary).get(key) is String:
				_edits[key] = edits_v[key]
	var contributors_v: Variant = d.get("contributors")
	if contributors_v is Dictionary:
		for key: Variant in contributors_v:
			var c: Variant = contributors_v[key]
			if c is Dictionary and c.get("name") is String and (c.get("bits") is float or c.get("bits") is int):
				_contributors[str(key)] = {"name": c["name"], "bits": maxi(int(c["bits"]), 0)}


func save_state() -> bool:
	if _save_blocked:
		return false
	return RSPaidLedger.write_file(path, tmp_path, {"version": VERSION, "goal": _goal, "edits": _edits,
		"contributors": _contributors}) == OK
#endregion
