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
#
# Cooldown (Entry.cooldown_s, 0 = none, the default): enforced in run(), so it
# applies to rewards, power-ups and SKUs only (chat commands never come here).
# It is measured from the START: the moment run() last accepted this entry (ran
# it, or put it in its queue). Fire-and-forget effects have no end signal, so
# the end can't be used. A trigger inside the window is skipped (info log,
# Entry.cooldown_skips + 1) and does not extend the window; a trigger dropped by
# a full queue doesn't start one.
#
# Queue policy (opt-in, use_queue(); default none = fire-and-forget): entries
# sharing one Queue run one at a time in arrival order, each awaited to
# completion, so their callable must return when the effect is done (a
# coroutine that awaits to the end). See Queue for the cap, gap and age rules.
# Paid entries (a table made with paid = true: power-ups, SKUs) can queue but
# never age-skip: Entry.max_age_s is refused on them.
#
# Not on this policy, on purpose (different semantics, see each file): Cheer!
# (RSCheer, queue of one), slots (RSSlots, newest replaces the waiting spin),
# event alerts (RSEventAlerts, 4 concurrent, evict oldest), nuke
# (physics_scene, busy-drop + 10 s).
class_name RSEffects
extends RefCounted

static var _log: TwitchLogger = TwitchLogger.new(&"RSEffects")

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


## One trigger waiting in a Queue.
class Pending:
	var entry: Entry
	var user: RSUser
	var data: RSTwitchEventData
	## Time.get_ticks_msec() when it was queued.
	var queued_ms: int

	func _init(p_entry: Entry, p_user: RSUser, p_data: RSTwitchEventData) -> void:
		entry = p_entry
		user = p_user
		data = p_data
		queued_ms = Time.get_ticks_msec()


## Opt-in FIFO shared by every entry that uses it (use_queue()): one run at a
## time, in arrival order, each awaited to completion.
## - cap: how many may WAIT (the one running, or sitting out its gap, isn't
##   counted). Beyond it the newest trigger is dropped (logged, `dropped` + 1).
## - gap_s: minimum pause between the end of one run and the start of the
##   next, also when the queue went idle less than gap_s ago.
## - Age: an entry's max_age_s (cosmetic entries only) skips a trigger that
##   waited longer than that since it was queued (logged, `stale` + 1). Age is
##   measured from enqueue time on the local clock: relay frames carry no
##   reliable local timestamp (`ts` is server time).
class Queue:
	var name: String
	var cap: int
	var gap_s: float
	## Runs started, triggers dropped over cap, triggers skipped as too old.
	var runs: int = 0
	var dropped: int = 0
	var stale: int = 0
	var _waiting: Array[Pending] = []
	var _busy: bool = false
	var _last_end_ms: int = -1

	func _init(p_name: String, p_cap: int, p_gap_s: float = 0.0) -> void:
		name = p_name
		cap = maxi(p_cap, 0)
		gap_s = maxf(p_gap_s, 0.0)

	## True while a run is playing, sitting out its gap, or triggers are waiting.
	func is_busy() -> bool:
		return _busy

	func waiting_count() -> int:
		return _waiting.size()

	## Queues one trigger and starts draining when idle. False if dropped.
	func push(e: Entry, user: RSUser, data: RSTwitchEventData) -> bool:
		if _busy and _waiting.size() >= cap:
			dropped += 1
			RSEffects._log.i("Queue '%s': '%s' dropped, %d already waiting (cap %d)" % [name, e.key, _waiting.size(), cap])
			return false
		_waiting.append(Pending.new(e, user, data))
		if _busy:
			RSEffects._log.i("Queue '%s': '%s' queued (%d waiting)" % [name, e.key, _waiting.size()])
		else:
			_drain() # coroutine, not awaited: the first run starts in this call
		return true

	func _drain() -> void:
		_busy = true
		while not _waiting.is_empty():
			var p: Pending = _waiting.pop_front()
			if _last_end_ms >= 0 and gap_s > 0.0:
				var wait_s: float = gap_s - float(Time.get_ticks_msec() - _last_end_ms) / 1000.0
				if wait_s > 0.0:
					await RS.get_tree().create_timer(wait_s).timeout
			var age_s: float = float(Time.get_ticks_msec() - p.queued_ms) / 1000.0
			# Paid entries never age-skip, even if max_age_s got set somehow.
			if not p.entry.paid and p.entry.max_age_s > 0.0 and age_s > p.entry.max_age_s:
				stale += 1
				RSEffects._log.i("Queue '%s': '%s' skipped, waited %.1f s (max_age_s %.1f)" % [name, p.entry.key, age_s, p.entry.max_age_s])
				continue
			runs += 1
			# A coroutine returns its function state here and is awaited to the
			# end; a plain function returns null and await passes straight on.
			await p.entry.run.call(p.user, p.data)
			_last_end_ms = Time.get_ticks_msec()
		_busy = false


class Entry:
	var key: String
	## Display label (future UI); = key for now.
	var label: String
	var run: Callable
	var gate: StringName = &""
	var vetted: bool = false
	## Paid trigger (power-up, extension SKU): set from the table. Never age-skips.
	var paid: bool = false
	## Seconds after an accepted trigger during which new triggers are skipped
	## (measured from the start, see the header). 0 = none.
	var cooldown_s: float = 0.0
	## Triggers skipped because the entry was on cooldown.
	var cooldown_skips: int = 0
	## Shared FIFO this entry runs through (use_queue()); null = fire-and-forget.
	var queue: Queue = null
	## Skip a queued trigger that waited longer than this (seconds since it was
	## queued; 0 = never). Cosmetic entries only: refused on paid entries, which
	## must run once per purchase however late (e.g. replayed after a restart).
	var max_age_s: float = 0.0:
		set(v):
			if v > 0.0 and paid:
				push_error("RSEffects: max_age_s refused on paid entry '%s' (paid effects never age-skip)" % key)
				RSEffects._log.e("max_age_s %.1f refused on paid entry '%s'; it stays 0" % [v, key])
				max_age_s = 0.0
			else:
				max_age_s = maxf(v, 0.0)
	## Time.get_ticks_msec() of the last accepted trigger; -1 = never.
	var _last_accept_ms: int = -1

	func _init(p_key: String, p_run: Callable, p_gate: StringName = &"", p_vetted: bool = false, p_label: String = "", p_paid: bool = false) -> void:
		key = p_key
		run = p_run
		gate = p_gate
		vetted = p_vetted
		paid = p_paid
		label = p_label if not p_label.is_empty() else p_key


var default_gate: StringName = GATE_NONE
## Every entry of this table is paid (power-ups, extension SKUs).
var paid: bool = false
var _entries: Dictionary = {} # key -> Entry, insertion order


func _init(p_default_gate: StringName = GATE_NONE, p_paid: bool = false) -> void:
	default_gate = p_default_gate
	paid = p_paid


## Adds (or replaces) the entry for key. gate null = this table's default_gate.
func add(key: String, fn: Callable, vetted: bool = false, gate: Variant = null, label: String = "") -> void:
	var g: StringName = default_gate if gate == null else StringName(gate)
	_entries[key] = Entry.new(key, fn, g, vetted, label, paid)


## Opts the entry for key into queue q (shared by reference) and sets its
## max_age_s (on a paid entry the age is refused and stays 0, but the entry
## still queues). Vetted entries can't queue: the vetting UI runs them later and
## can't be awaited. False (nothing changed) if vetted or unmapped.
func use_queue(key: String, q: Queue, max_age_s: float = 0.0) -> bool:
	var e: Entry = find(key)
	if e == null:
		push_error("RSEffects.use_queue: no entry '%s'" % key)
		return false
	if e.vetted:
		push_error("RSEffects.use_queue: '%s' is vetted and can't queue" % key)
		return false
	e.queue = q
	e.max_age_s = max_age_s
	return true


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


## Starts the effect, or queues it (Entry.queue), and returns at once (never
## awaits it). Skipped while the entry is on cooldown.
static func run(e: Entry, user: RSUser, data: RSTwitchEventData) -> void:
	var now: int = Time.get_ticks_msec()
	if e.cooldown_s > 0.0 and e._last_accept_ms >= 0:
		var left_s: float = e.cooldown_s - float(now - e._last_accept_ms) / 1000.0
		if left_s > 0.0:
			e.cooldown_skips += 1
			_log.i("Effect '%s' skipped: on cooldown (%.1f s left of %.1f s)" % [e.key, left_s, e.cooldown_s])
			return
	if e.queue != null and not e.vetted:
		if e.queue.push(e, user, data):
			e._last_accept_ms = now
		return
	e._last_accept_ms = now
	if e.vetted:
		RS.vetting.custom_rewards_vetting(e.run, data)
	else:
		e.run.call(user, data)
