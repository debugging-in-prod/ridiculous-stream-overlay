# Effect registry: trigger key (reward title / power-up title / extension SKU)
# -> effect, as data instead of match blocks. One RSEffects per trigger source;
# the tables are built in RSCustom._build_effects().
#
# Dispatch rule: run() never awaits the effect (fire-and-forget, same as the old
# match arms). Gate rule: an entry's gate (or the table's default_gate for keys
# with no entry) is a bool property name on RS.settings; "" = always open. The
# handlers check gates; run() doesn't.
# Vetted entries go through RS.vetting.custom_rewards_vetting(entry.run, data),
# so their callable takes (data); all others take (user: RSUser, data).
class_name RSEffects
extends RefCounted

const GATE_NONE := &""
const GATE_KEVIN := &"kevin_channel_extras"
## Paid relay event ids remembered for dedupe (RSCustom.paid_seen), like
## RSSlots.SLOTS_SEEN_CAP.
const PAID_SEEN_CAP := 256


## Bounded set of ids already handled: insertion-ordered, the oldest forgotten
## first once more than `cap` are remembered. Generalises RSSlots._slots_seen
## (which keeps its own copy for now; it could move onto this later).
class SeenIds:
	var cap: int
	var _ids: Dictionary = {} # id -> true, in insertion order

	func _init(p_cap: int) -> void:
		cap = p_cap

	## True if `id` was already recorded (a duplicate). Otherwise records it and
	## returns false. An empty id is never recorded and never a duplicate.
	func check_and_record(id: String) -> bool:
		if id.is_empty():
			return false
		if _ids.has(id):
			return true
		_ids[id] = true
		while _ids.size() > cap:
			_ids.erase(_ids.keys()[0])
		return false

	func size() -> int:
		return _ids.size()


class Entry:
	var key: String
	## Display label (future UI); = key for now.
	var label: String
	var run: Callable
	var gate: StringName = &""
	var vetted: bool = false
	## Stored only; cooldown enforcement is a later PR. 0 = none.
	var cooldown_s: float = 0.0

	func _init(p_key: String, p_run: Callable, p_gate: StringName = &"", p_vetted: bool = false, p_label: String = "") -> void:
		key = p_key
		run = p_run
		gate = p_gate
		vetted = p_vetted
		label = p_label if not p_label.is_empty() else p_key


var default_gate: StringName = GATE_NONE
var _entries: Dictionary = {} # key -> Entry, insertion order


func _init(p_default_gate: StringName = GATE_NONE) -> void:
	default_gate = p_default_gate


## Adds (or replaces) the entry for key. gate null = this table's default_gate.
func add(key: String, fn: Callable, vetted: bool = false, gate: Variant = null, label: String = "") -> void:
	var g: StringName = default_gate if gate == null else StringName(gate)
	_entries[key] = Entry.new(key, fn, g, vetted, label)


## The entry for key, or null if it's unmapped.
func find(key: String) -> Entry:
	return _entries.get(key, null)


func keys() -> PackedStringArray:
	return PackedStringArray(_entries.keys())


## The gate that applies to key: its entry's gate, else default_gate.
func gate_for(key: String) -> StringName:
	var e: Entry = find(key)
	return e.gate if e != null else default_gate


static func gate_open(gate: StringName) -> bool:
	return gate == GATE_NONE or RS.settings.get(gate) == true


## Starts the effect and returns at once (never awaits it).
static func run(e: Entry, user: RSUser, data: RSTwitchEventData) -> void:
	if e.vetted:
		RS.vetting.custom_rewards_vetting(e.run, data)
	else:
		e.run.call(user, data)
