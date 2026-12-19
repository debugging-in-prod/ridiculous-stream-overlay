# Effect registry: trigger key (reward title / power-up title / extension SKU)
# -> effect, as data instead of match blocks. One RSEffects per trigger source;
# the tables are built in RSCustom._build_effects().
#
# Dispatch rule: run() never awaits the effect (fire-and-forget, same as the old
# match arms). It returns a RunResult (STARTED / QUEUED = accepted, ON_COOLDOWN /
# DROPPED = the effect will not run); callers may ignore it. Gate rule: an
# entry's gate (or the table's default_gate for keys with no entry) is a bool
# property name on RS.settings; "" = always open. The handlers check gates;
# run() doesn't.
# Vetted entries go through RS.vetting.custom_rewards_vetting(entry.run, data),
# so their callable takes (data); all others take (user: RSUser, data).
#
# Cooldown (Entry.cooldown_s, 0 = none, the default): enforced in run(), so it
# applies to channel-point rewards only (chat commands never come here). It is
# refused on paid entries (power-ups, SKUs), like max_age_s: a paid trigger must
# run once per purchase, so a cooldown would swallow purchases.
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
# never age-skip, never cool down and are never dropped by the queue cap:
# Entry.max_age_s and Entry.cooldown_s are refused on them.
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
## Paid relay event ids remembered for dedupe, per set (RSCustom.paid_seen for
## power-ups and SKUs, RSCustom.cheer_seen for cheers), like
## RSSlots.SLOTS_SEEN_CAP.
const PAID_SEEN_CAP := 256
## Default Queue.watchdog_s: how long one queued run may take before the queue
## gives up on it and moves on.
const QUEUE_WATCHDOG_S := 10.0

## What run() did with a trigger. STARTED and QUEUED are accepted (accepted());
## ON_COOLDOWN and DROPPED (a full queue) mean the effect will not run.
enum RunResult { STARTED, QUEUED, ON_COOLDOWN, DROPPED }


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

	## Removes `id` so a later check_and_record(id) is not a duplicate. No-op if
	## it isn't recorded.
	func forget(id: String) -> void:
		_ids.erase(id)

	func has(id: String) -> bool:
		return _ids.has(id)

	func size() -> int:
		return _ids.size()

	## The remembered ids, oldest first (saved by RSCustom._save_paid_ledger).
	func ids() -> Array:
		return _ids.keys()

	## Records `saved` (oldest first, as ids() returns them) without counting
	## duplicates, keeping the newest `cap` (RSCustom._load_paid_ledger).
	func restore(saved: Array) -> void:
		for id_v: Variant in saved:
			check_and_record(str(id_v))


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
## - cap: how many cosmetic triggers may WAIT (the one running, or sitting out
##   its gap, isn't counted). Beyond it the newest cosmetic trigger is dropped
##   (warning with who, the event id and seq; `dropped` + 1,
##   `last_dropped_desc`) and run() returns DROPPED. Paid triggers (Entry.paid)
##   are never dropped: past the cap they still queue (info log, `over_cap`
##   + 1), so every purchase plays, however long the backlog.
## - gap_s: minimum pause between the end of one run and the start of the
##   next, also when the queue went idle less than gap_s ago.
## - Age: an entry's max_age_s (cosmetic entries only) skips a trigger that
##   waited longer than that since it was queued (logged, `stale` + 1). Age is
##   measured from enqueue time on the local clock: relay frames carry no
##   reliable local timestamp (`ts` is server time).
## - Watchdog: a run that hasn't returned after watchdog_s is abandoned (error,
##   `timeouts` + 1) and the queue moves on after the normal gap, so one effect
##   that never returns can't block every later trigger. GDScript can't race two
##   awaits, so each run gets a token: the effect runs in its own coroutine
##   (_run_one) and a SceneTreeTimer fires the watchdog; whichever comes first
##   calls _finish_run(token), which wakes the drain loop. The later one finds
##   the token already over (or no longer current) and does nothing, so an
##   abandoned effect that returns late never releases a newer run. If the
##   entry has an abort hook (Entry.abort, set_abort()), the watchdog calls it
##   (warning, `aborts` + 1) before moving on, and only then: never on a normal
##   return. The abandoned coroutine itself keeps running; the hook must make it
##   harmless when it resumes (see RSCustom.abort_jumpscare).
## - Persistence: the queue itself writes nothing. It emits waiting_changed
##   whenever a trigger joins it or leaves it to run (or to be age-skipped);
##   pending_snapshot() lists what hasn't started yet. RSCustom saves the paid
##   ones (RSPaidLedger) and restores them at start, so queued scares survive a
##   quit or crash. Cosmetic triggers are not saved.
class Queue:
	## Emitted when the run with this token is over (returned or timed out).
	signal run_finished(token: int)
	## Emitted when a trigger was queued, or left the queue (its run is about to
	## start, or it was age-skipped). See pending_snapshot().
	signal waiting_changed

	var name: String
	var cap: int
	var gap_s: float
	## Seconds one run may take before it is abandoned; <= 0 = no watchdog.
	## Public so tests can shorten it.
	var watchdog_s: float = RSEffects.QUEUE_WATCHDOG_S
	## Runs started, triggers dropped over cap, triggers skipped as too old, runs
	## abandoned by the watchdog.
	var runs: int = 0
	var dropped: int = 0
	var stale: int = 0
	var timeouts: int = 0
	## Abandoned runs whose entry had an abort hook (Entry.abort) that was called.
	var aborts: int = 0
	## Paid triggers queued past the cap (never dropped, see the class doc).
	var over_cap: int = 0
	## Who/what was dropped last ("" = nothing yet): the same text as in the drop
	## warning, kept for tests and the debugger.
	var last_dropped_desc: String = ""
	var _waiting: Array[Pending] = []
	## Taken off _waiting by _drain but still sitting out the gap before its run
	## starts (null otherwise). Still pending: listed by pending_snapshot().
	var _next: Pending = null
	var _busy: bool = false
	var _last_end_ms: int = -1
	## Token of the current (or last) run, and of the last run that is over.
	var _token: int = 0
	var _done_token: int = 0

	func _init(p_name: String, p_cap: int, p_gap_s: float = 0.0) -> void:
		name = p_name
		cap = maxi(p_cap, 0)
		gap_s = maxf(p_gap_s, 0.0)

	## True while a run is playing, sitting out its gap, or triggers are waiting.
	## Not while idle inside the gap after its last run: see gap_left_s().
	func is_busy() -> bool:
		return _busy

	## Seconds of the gap after the last run that are still left (<= 0 = over,
	## or no run yet): a trigger pushed now waits this long before it starts.
	## Read-only; tests use it to start from a queue that runs a push at once.
	func gap_left_s() -> float:
		if _last_end_ms < 0 or gap_s <= 0.0:
			return 0.0
		return gap_s - float(Time.get_ticks_msec() - _last_end_ms) / 1000.0

	func waiting_count() -> int:
		return _waiting.size()

	## Every trigger whose run hasn't started yet, in the order they will run:
	## the one sitting out the gap (if any), then the waiting ones.
	func pending_snapshot() -> Array[Pending]:
		var out: Array[Pending] = []
		if _next != null:
			out.append(_next)
		out.append_array(_waiting)
		return out

	## Queues one trigger and starts draining when idle. False if dropped (a
	## cosmetic trigger over the cap; a paid one is never dropped).
	func push(e: Entry, user: RSUser, data: RSTwitchEventData) -> bool:
		if _busy and _waiting.size() >= cap and e.paid:
			over_cap += 1
			RSEffects._log.i("Queue '%s': paid '%s' from %s queued past the cap (%d waiting, cap %d)" % [
				name, e.key, RSEffects.describe(user, data), _waiting.size(), cap])
		elif _busy and _waiting.size() >= cap:
			dropped += 1
			last_dropped_desc = "'%s' from %s" % [e.key, RSEffects.describe(user, data)]
			var msg: String = "Queue '%s': %s dropped, %d already waiting (cap %d)" % [name, last_dropped_desc, _waiting.size(), cap]
			RSEffects._log.w(msg)
			# The RSEffects logger is off unless twitcher/logs/RSEffects is set in
			# project.godot; this copy always reaches the console / log file.
			push_warning("RSEffects: " + msg)
			return false
		_waiting.append(Pending.new(e, user, data))
		waiting_changed.emit()
		if _busy:
			RSEffects._log.i("Queue '%s': '%s' queued (%d waiting)" % [name, e.key, _waiting.size()])
		else:
			_drain() # coroutine, not awaited: the first run starts in this call
		return true

	func _drain() -> void:
		_busy = true
		while not _waiting.is_empty():
			var p: Pending = _waiting.pop_front()
			_next = p
			if _last_end_ms >= 0 and gap_s > 0.0:
				var wait_s: float = gap_s - float(Time.get_ticks_msec() - _last_end_ms) / 1000.0
				if wait_s > 0.0:
					await RS.get_tree().create_timer(wait_s).timeout
			# It leaves the pending list only now, right before its run starts.
			_next = null
			waiting_changed.emit()
			var age_s: float = float(Time.get_ticks_msec() - p.queued_ms) / 1000.0
			# Paid entries never age-skip, even if max_age_s got set somehow.
			if not p.entry.paid and p.entry.max_age_s > 0.0 and age_s > p.entry.max_age_s:
				stale += 1
				RSEffects._log.i("Queue '%s': '%s' skipped, waited %.1f s (max_age_s %.1f)" % [name, p.entry.key, age_s, p.entry.max_age_s])
				continue
			runs += 1
			_token += 1
			var token: int = _token
			# Runs synchronously up to the effect's first await; a plain function
			# (or a coroutine that never awaits) is already over when this returns,
			# so no watchdog timer is made for it.
			_run_one(p, token)
			if _done_token != token:
				if watchdog_s > 0.0:
					var started_ms: int = Time.get_ticks_msec()
					# `token`, `p` and `started_ms` are per-iteration locals, so the
					# lambda captures this run's values.
					RS.get_tree().create_timer(watchdog_s).timeout.connect(
						func() -> void: _on_watchdog(token, p, started_ms))
				while _done_token != token:
					await run_finished
			_last_end_ms = Time.get_ticks_msec()
		_busy = false

	# The effect, awaited to its end in its own coroutine. A coroutine returns its
	# function state here and is awaited to the end; a plain function returns
	# null and await passes straight on.
	func _run_one(p: Pending, token: int) -> void:
		await p.entry.run.call(p.user, p.data)
		_finish_run(token)

	# Watchdog timer for run `token`. Does nothing if that run is already over
	# (the usual case: the timer outlives a quick effect and is simply ignored).
	func _on_watchdog(token: int, p: Pending, started_ms: int) -> void:
		if token != _token or _done_token == token:
			return
		timeouts += 1
		var secs: float = float(Time.get_ticks_msec() - started_ms) / 1000.0
		var msg: String = "Queue '%s': '%s' from %s did not return after %.1f s (watchdog %.1f s); abandoned, moving on" % [
			name, p.entry.key, RSEffects.describe(p.user, p.data), secs, watchdog_s]
		RSEffects._log.e(msg)
		push_error("RSEffects: " + msg)
		# Stop what the abandoned effect left on screen / playing, so the next
		# run starts clean. Only here: a run that returns normally never aborts.
		if p.entry.abort.is_valid():
			aborts += 1
			var amsg: String = "Queue '%s': aborting abandoned '%s'" % [name, p.entry.key]
			RSEffects._log.w(amsg)
			push_warning("RSEffects: " + amsg)
			p.entry.abort.call()
		_finish_run(token)

	# Marks run `token` over and wakes the drain loop. Ignored if a newer run is
	# current (an abandoned effect returning late) or it is already over.
	func _finish_run(token: int) -> void:
		if token != _token or _done_token == token:
			return
		_done_token = token
		run_finished.emit(token)


class Entry:
	var key: String
	## Display label (future UI); = key for now.
	var label: String
	var run: Callable
	var gate: StringName = &""
	var vetted: bool = false
	## Paid trigger (power-up, extension SKU): set from the table. Never age-skips.
	var paid: bool = false
	## Name of the table it belongs to (RSEffects.name, set by add()): saved with
	## a pending paid trigger so RSCustom can find the entry again at start.
	var table: String = ""
	## Seconds after an accepted trigger during which new triggers are skipped
	## (measured from the start, see the header). 0 = none. Refused on paid
	## entries (stays 0): they must run once per purchase.
	var cooldown_s: float = 0.0:
		set(v):
			if v > 0.0 and paid:
				push_error("RSEffects: cooldown_s refused on paid entry '%s' (paid effects never cool down)" % key)
				RSEffects._log.e("cooldown_s %.1f refused on paid entry '%s'; it stays 0" % [v, key])
				cooldown_s = 0.0
			else:
				cooldown_s = maxf(v, 0.0)
	## Triggers skipped because the entry was on cooldown.
	var cooldown_skips: int = 0
	## Shared FIFO this entry runs through (use_queue()); null = fire-and-forget.
	var queue: Queue = null
	## Optional, no arguments (set_abort()): called by the queue's watchdog when
	## it abandons a run of this entry, to stop what the effect left behind.
	## Never called on a normal return or for unqueued runs. Empty = none.
	var abort: Callable = Callable()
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
## Table name ("" = unnamed), copied onto each entry (Entry.table). Paid tables
## are named ("power_up", "extension") so a saved pending trigger names its table.
var name: String = ""
var _entries: Dictionary = {} # key -> Entry, insertion order


func _init(p_default_gate: StringName = GATE_NONE, p_paid: bool = false, p_name: String = "") -> void:
	default_gate = p_default_gate
	paid = p_paid
	name = p_name


## Adds (or replaces) the entry for key. gate null = this table's default_gate.
func add(key: String, fn: Callable, vetted: bool = false, gate: Variant = null, label: String = "") -> void:
	var g: StringName = default_gate if gate == null else StringName(gate)
	var e := Entry.new(key, fn, g, vetted, label, paid)
	e.table = name
	_entries[key] = e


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


## Sets the entry's abort hook (Entry.abort: a no-argument callable the queue's
## watchdog calls when it abandons a run of this entry). Only useful on a queued
## entry: on an entry that isn't queued (Entry.queue == null) the hook is still
## set but never called, so that logs a warning. False (nothing changed) if
## unmapped.
func set_abort(key: String, fn: Callable) -> bool:
	var e: Entry = find(key)
	if e == null:
		push_error("RSEffects.set_abort: no entry '%s'" % key)
		return false
	if e.queue == null:
		var msg := "RSEffects.set_abort: '%s' is not queued, its abort hook will never be called" % key
		push_warning(msg)
		_log.w(msg)
	e.abort = fn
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
## awaits it). Skipped while the entry is on cooldown. Returns what it did
## (RunResult); callers that don't care can ignore it.
static func run(e: Entry, user: RSUser, data: RSTwitchEventData) -> RunResult:
	var now: int = Time.get_ticks_msec()
	if e.cooldown_s > 0.0 and e._last_accept_ms >= 0:
		var left_s: float = e.cooldown_s - float(now - e._last_accept_ms) / 1000.0
		if left_s > 0.0:
			e.cooldown_skips += 1
			_log.i("Effect '%s' skipped: on cooldown (%.1f s left of %.1f s)" % [e.key, left_s, e.cooldown_s])
			return RunResult.ON_COOLDOWN
	if e.queue != null and not e.vetted:
		if not e.queue.push(e, user, data):
			return RunResult.DROPPED
		e._last_accept_ms = now
		return RunResult.QUEUED
	e._last_accept_ms = now
	if e.vetted:
		RS.vetting.custom_rewards_vetting(e.run, data)
	else:
		e.run.call(user, data)
	return RunResult.STARTED


## True if run() took the trigger: it ran (or went to vetting) or is queued.
static func accepted(r: RunResult) -> bool:
	return r == RunResult.STARTED or r == RunResult.QUEUED


## "<who> (event id <id|none>, seq <n>)" for log lines. <who> is the RSUser's
## display name or login, else the event's (data.display_name / username), else
## "?". Either argument may be null.
static func describe(user: RSUser, data: RSTwitchEventData) -> String:
	var who: String = ""
	if user != null:
		who = user.display_name if not user.display_name.is_empty() else user.username
	if who.is_empty() and data != null:
		who = data.display_name if not data.display_name.is_empty() else data.username
	if who.is_empty():
		who = "?"
	var id: String = "none"
	var seq: int = 0
	if data != null:
		if not data.relay_event_id.is_empty():
			id = data.relay_event_id
		seq = data.relay_seq
	return "%s (event id %s, seq %d)" % [who, id, seq]
