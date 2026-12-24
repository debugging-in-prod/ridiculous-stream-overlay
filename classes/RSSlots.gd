extends Node
class_name RSSlots
## Slot machine widget (nivek relay kind "slots"), split out of RSCustom.
## Created in code under Modules by RSMain.start_everything (RS.slots).
## RSCustom keeps forwarders (RS.custom.on_slots_spun, RS.custom.slots_runs,
## RSCustom.SLOTS_*, RSCustom.slots_layout, ...).

static var _log: TwitchLogger = TwitchLogger.new(&"RSSlots")

# Slot machine widget (see on_slots_spun / slots_spin): a small panel in the
# top-right corner whose three procedurally drawn reels spin and stop on the
# result of a nivek relay "slots" event. nivek decides and pays the spin; the
# overlay only shows it. Generic (not behind kevin_channel_extras); gated by
# RS.settings.slots_widget_enabled.
const SLOTS_GROUP := &"rs_slots"
# Above the follow/raid/sub alerts (100) and the cheerleaders (101), below
# JumpscareLayer (128). The widget sits in the top-right corner, clear of both.
const SLOTS_LAYER := 102
# Every size of the widget is a base value times SLOTS_SCALE_UP, so this one
# number grows or shrinks the whole thing (sizes, gaps, offsets, fonts, outlines,
# symbols, glow, sparkles). The fit-to-viewport shrink in _slots_start comes on top.
const SLOTS_SCALE_UP := 2.4
const SLOTS_SIZE := Vector2(200.0, 90.0) * SLOTS_SCALE_UP # panel size at fit 1 (1080p)
const SLOTS_MARGIN := 24.0 * SLOTS_SCALE_UP # minimum gap to the top and right edges at fit 1 (see slots_inset)
const SLOTS_REEL_SIZE := Vector2(52.0, 46.0) * SLOTS_SCALE_UP # symbols scale with the reel
const SLOTS_REEL_GAP := 8.0 * SLOTS_SCALE_UP
const SLOTS_REELS_Y := 23.0 * SLOTS_SCALE_UP # top of the reels, below the name row
const SLOTS_TEXT_PAD := 8.0 * SLOTS_SCALE_UP # left/right inset of both labels
const SLOTS_NAME_Y := 3.0 * SLOTS_SCALE_UP
const SLOTS_LABEL_H := 20.0 * SLOTS_SCALE_UP
# Pixel sizes before SLOTS_SCALE_UP, rounded by _slots_px.
const SLOTS_FONT_PX := 13.0
const SLOTS_OUTLINE_PX := 4.0
const SLOTS_CORNER_PX := 10.0
const SLOTS_BORDER_PX := 2.0
const SLOTS_GOLD_BORDER_PX := 3.0
# Win only: a warm radial back-light behind the panel (SLOTS_GLOW_SPREAD times
# the panel size, centered on it) and CPUParticles2D sparkles over it.
const SLOTS_GLOW_SPREAD := 1.6
const SLOTS_GLOW_COLOR := Color("ffbf3a")
const SLOTS_SPARKLE_AMOUNT := 40
const SLOTS_SPARKLE_LIFETIME := 0.9 # seconds, not scaled by slots_seconds_scale
# Sounds (original, synthesized; see docs/FEATURES.md). spin.ogg has the three
# reel-stop clunks baked in at SLOTS_SFX_CLUNKS (file time); it is started at
# SLOTS_SFX_SPIN_AT so they land on SLOTS_REEL_STOPS. win.ogg plays at the
# reveal of a win. A loss gets no sound beyond the spin.
const SLOTS_DIR := "res://local_res/slots/"
const SLOTS_SFX_SPIN := SLOTS_DIR + "spin.ogg"
const SLOTS_SFX_WIN := SLOTS_DIR + "win.ogg"
# Volume of the spin and win players: 40% amplitude, 20*log10(0.4), about
# -8 dB. Only the slots players; Cheer!, alerts and the buses are untouched.
# The base level at slots_volume_percent 100 (see slots_sfx_db).
const SLOTS_SFX_VOLUME_DB := -7.9588
const SLOTS_SYMBOLS := ["cherry", "lemon", "bell", "star", "seven", "bar"]
# Age cut-off for spins (see slots_stale_reason): a live spin is only dropped
# when the relay logged it more than this after created_at (both nivek server
# times); a replayed spin (backlog before the relay's "ready", e.g. after a
# restart) is dropped when it is this much older than the newest event of the
# connection, or than the local clock, or has no timestamp. Future timestamps
# (clock skew) are never dropped.
const SLOTS_MAX_AGE_S := 30.0
const SLOTS_SEEN_CAP := 256 # spin_ids remembered for dedupe; oldest dropped first
const SLOTS_TEXT_MAX := 24 # user_name / unit_name are cut to this many chars
# Timeline, in seconds from the start of a run (scaled by slots_seconds_scale).
const SLOTS_IN := 0.3 # slide + fade in from the right edge
# The reels spin 1 s longer than the first version (stops were 1.0/1.4/1.8,
# reveal 1.85); only the spin got longer, the flash/hold/fade after the reveal
# is unchanged.
const SLOTS_REEL_STOPS := [2.0, 2.4, 2.8] # reels stop left to right
const SLOTS_REVEAL := 2.85 # result text shown
# Where the three reel-stop clunks sit in spin.ogg (file time; Kevin's file is
# not edited), and when in the run the full spin.ogg is started so each clunk
# lands on its reel stop: SLOTS_REEL_STOPS[i] == SLOTS_SFX_SPIN_AT + SLOTS_SFX_CLUNKS[i]
# (smoke check slots_spin_duration). A win cuts it at the reveal, i.e. at file
# time 1.85 as before.
const SLOTS_SFX_CLUNKS := [1.0, 1.4, 1.8]
const SLOTS_SFX_SPIN_AT := 1.0
# Lead-in so the extra first second isn't silent: spin.ogg also plays from the
# start of the run, cut after this many seconds (before its own first clunk at
# 1.0, with 0.1 s to spare for frame and audio-mix timing), i.e. only the
# clunk-free whir. Then the full file restarts at SLOTS_SFX_SPIN_AT. 0 = no
# lead-in (silence until SLOTS_SFX_SPIN_AT).
const SLOTS_SFX_LEAD_IN_S := 0.9
const SLOTS_LOSE_DIM := 0.2
const SLOTS_LOSE_HOLD := 1.0
const SLOTS_WIN_FLASH := 0.75 # gold border pulse + reel flash, three times
const SLOTS_WIN_HOLD := 2.0
const SLOTS_OUT := 0.4
const SLOTS_SPIN_RATE := 14.0 # symbols scrolled per second of reel run
const SLOTS_GOLD := Color("ffd23f")
# Win tiers, by the winning symbol (nivek's payload has no tier field; a win is
# always three of a kind). Symbols not listed are SLOTS_TIER_WIN.
const SLOTS_TIER_WIN := 0 # the ordinary win (cherry, lemon, bell, star)
const SLOTS_TIER_BIG := 1 # BAR-BAR-BAR
const SLOTS_TIER_JACKPOT := 2 # 7-7-7
const SLOTS_SYMBOL_TIERS := {"bar": SLOTS_TIER_BIG, "seven": SLOTS_TIER_JACKPOT}
# How each tier celebrates, indexed by tier:
#   title     banner under the panel ("" = none)
#   flash_s, pulses   length of the reveal flash and its number of pulses
#             (the bigger tiers pulse slower: under three flashes a second)
#   hold_s, breaths   hold after the flash; the back-light breathes this often
#   color, glow       gold border / amount text, and back-light colour
#   rainbow   border, back-light and banner cycle through the hues instead
#   sparkles, coins, rain   particles: off the panel, coins thrown from the
#             panel, coins falling across the whole screen (0 = none)
#   encores   the win jingle again, [seconds after the reveal, pitch] each.
#             win.ogg is 2.1 s long; every encore ends before the fade-out.
const SLOTS_TIERS := [
	{"title": "", "flash_s": SLOTS_WIN_FLASH, "pulses": 3, "hold_s": SLOTS_WIN_HOLD, "breaths": 2,
		"color": SLOTS_GOLD, "glow": SLOTS_GLOW_COLOR, "rainbow": false,
		"sparkles": SLOTS_SPARKLE_AMOUNT, "coins": 0, "rain": 0, "encores": []},
	{"title": "BIG WIN!", "flash_s": 1.4, "pulses": 4, "hold_s": 3.0, "breaths": 3,
		"color": Color("6fdcff"), "glow": Color("3fa9ff"), "rainbow": false,
		"sparkles": 80, "coins": 30, "rain": 0, "encores": [[2.1, 1.12]]},
	{"title": "JACKPOT!", "flash_s": 2.4, "pulses": 6, "hold_s": 5.0, "breaths": 5,
		"color": SLOTS_GOLD, "glow": Color.WHITE, "rainbow": true,
		"sparkles": 140, "coins": 50, "rain": 120, "encores": [[2.1, 1.12], [4.0, 1.26]]},
]
const SLOTS_BANNER_FONT_PX := 20.0 # before SLOTS_SCALE_UP
const SLOTS_BANNER_GAP := 1.0 * SLOTS_SCALE_UP
const SLOTS_BANNER_H := 24.0 * SLOTS_SCALE_UP # stays inside the back-light's overflow
const SLOTS_REEL_POP := 1.08 # big win / jackpot: the reels grow by this for a moment
const SLOTS_RAINBOW_S := 1.5 # seconds per trip through the hues
const SLOTS_COIN_LIFETIME := 1.3 # seconds, not scaled by slots_seconds_scale
const SLOTS_RAIN_LIFETIME := 1.9

## Slots counters (read by tests/smoke_all.gd): runs started; pending spins
## replaced by a newer one before they could play; and spins that never reached
## the queue because they were a duplicate spin_id, stale, invalid, or arrived
## while the widget was turned off.
var slots_runs := 0
var slots_dropped := 0
var slots_duplicates := 0
var slots_stale := 0
var slots_invalid := 0
var slots_suppressed := 0
## Times a run requested spin.ogg (every run) and win.ogg (wins only); counted
## even when the file could not be loaded (read by tests/smoke_all.gd).
var slots_spin_sfx_plays := 0
var slots_win_sfx_plays := 0
## Times the win jingle was played again for a big win or jackpot (the first
## play is in slots_win_sfx_plays). With the slots sound off or at 0 % none of
## the three sound counters moves.
var slots_encore_sfx_plays := 0
## Tests only: every slots duration is multiplied by this (> 0).
var slots_seconds_scale := 1.0
## Tests only: when each step of the latest run happened, in seconds since its
## _slots_start ("spin_id", "lead_in" / "lead_in_cut" / "spin_sfx" for
## spin.ogg, "reel_1".."reel_3", "reveal", "win_fx"); read by
## tests/smoke_all.gd (slots_spin_duration).
var slots_marks: Dictionary = {}
var _slots_t0_usec := 0
var _slots_layer: CanvasLayer
var _slots_sfx_loaded := false
var _slots_spin_sfx: AudioStream
var _slots_win_sfx: AudioStream
var _slots_pending: Dictionary = {}
var _slots_seen: Dictionary = {} # spin_id -> true, in insertion order
static var _slots_time_re: RegEx


func start() -> void:
	if RS.nivek_relay:
		# Slot machine spins -- relay-only, generic (not Kevin-specific).
		RS.nivek_relay.slots_spun.connect(on_slots_spun)
	# Same for the slots spin / win sounds.
	_slots_load_sfx.call_deferred()


#region Slots (nivek relay kind "slots")
func is_slots_running() -> bool:
	return is_instance_valid(_slots_layer) and not _slots_layer.is_queued_for_deletion()


func is_slots_queued() -> bool:
	return not _slots_pending.is_empty()


## spin_id of the spin waiting for the current run to finish, or "".
func slots_pending_spin_id() -> String:
	return str(_slots_pending.get("spin_id", ""))


## Length of one run in seconds (before slots_seconds_scale). `tier` (see
## slots_tier) only matters for a win.
func slots_run_seconds(win: bool, tier: int = SLOTS_TIER_WIN) -> float:
	if win:
		var look: Dictionary = SLOTS_TIERS[tier]
		return SLOTS_REVEAL + float(look["flash_s"]) + float(look["hold_s"]) + SLOTS_OUT
	return SLOTS_REVEAL + SLOTS_LOSE_DIM + SLOTS_LOSE_HOLD + SLOTS_OUT


## Celebration tier of three reel symbols: SLOTS_TIER_JACKPOT for 7-7-7,
## SLOTS_TIER_BIG for BAR-BAR-BAR, else SLOTS_TIER_WIN (also for anything that
## isn't three of a kind; a loss never celebrates).
static func slots_tier(symbols: PackedStringArray) -> int:
	if symbols.size() != 3 or symbols[0] != symbols[1] or symbols[1] != symbols[2]:
		return SLOTS_TIER_WIN
	return int(SLOTS_SYMBOL_TIERS.get(symbols[0], SLOTS_TIER_WIN))


## Player volume for the "slots volume" setting: SLOTS_SFX_VOLUME_DB at 100 %,
## scaled by the linear amplitude percent / 100 below that, RSSfx.SILENT_DB at
## 0. The Effects bus (the "Effects volume" slider) comes on top.
static func slots_sfx_db(percent: int) -> float:
	var p := RSSfx.clamp_percent(percent)
	if p <= 0:
		return RSSfx.SILENT_DB
	return SLOTS_SFX_VOLUME_DB + linear_to_db(p / 100.0)


## The slots sounds are on (RS.settings.slots_sound_enabled) and not at 0 %.
func is_slots_sound_on() -> bool:
	return RS.settings.slots_sound_enabled and RS.settings.slots_volume_percent > 0


## Applies a changed slots sound toggle / volume to a run that is playing: its
## players follow the volume at once and stop when the sound is turned off.
## Turned back on, the run's next sound plays again.
func apply_sound_settings() -> void:
	if not is_slots_running():
		return
	for n: Node in _slots_layer.find_children("*", "AudioStreamPlayer", false, false):
		var player := n as AudioStreamPlayer
		player.volume_db = slots_sfx_db(RS.settings.slots_volume_percent)
		if not is_slots_sound_on():
			player.stop()


## Relay kind "slots" (RSNivekRelay.slots_spun). nivek has already decided and
## paid the spin, so this only decides whether to animate it:
##   1. invalid payload (see slots_parse) -> dropped, slots_invalid;
##   2. spin_id seen before (replay, duplicate frame) -> dropped, slots_duplicates.
##      The last SLOTS_SEEN_CAP spin_ids are remembered, oldest forgotten first;
##   3. too old (slots_stale_reason with `ctx`) -> dropped, slots_stale;
##   4. widget turned off (RS.settings.slots_widget_enabled) -> slots_suppressed;
##   5. otherwise slots_spin().
## `ctx` is the relay context (see RSNivekRelay.slots_spun): {replay: bool,
## ts: float, newest_ts: float}. The default {} means a live event without a
## server timestamp, which is always fresh, so direct callers (tests) play.
## Dedupe lives here rather than in the relay so it also covers spins that are
## stale or hidden, and so the smoke test can drive it with synthetic frames.
## The relay's cursor advances in every case.
func on_slots_spun(payload: Dictionary, ctx: Dictionary = {}) -> void:
	var data := slots_parse(payload)
	if data.is_empty():
		slots_invalid += 1
		return
	var spin_id: String = data["spin_id"]
	if _slots_seen.has(spin_id):
		slots_duplicates += 1
		_log.i("Slots: spin %s already seen, ignored" % spin_id)
		return
	_slots_seen[spin_id] = true
	while _slots_seen.size() > SLOTS_SEEN_CAP:
		_slots_seen.erase(_slots_seen.keys()[0])
	var stale := slots_stale_reason(str(data["created_at"]), ctx, Time.get_unix_time_from_system())
	if not stale.is_empty():
		slots_stale += 1
		_log.w("Slots: spin %s %s (max %.0f s), not shown" % [spin_id, stale, SLOTS_MAX_AGE_S])
		return
	if not RS.settings.slots_widget_enabled:
		slots_suppressed += 1
		_log.i("Slots: widget turned off, spin %s not shown" % spin_id)
		return
	slots_spin(data)


## Checks a raw relay payload against the nivek contract and returns a clean
## copy ({spin_id, result, symbols: PackedStringArray, user_id, user_login,
## user_name, unit_name, bet, payout, new_balance, created_at}), or {} (logged)
## when it is unusable: no spin_id, result not "win"/"lose", symbols not exactly
## three known ids, or symbols that contradict the result (a win is three of a
## kind, a loss never is). Missing optional fields become "" or 0.
static func slots_parse(payload: Dictionary) -> Dictionary:
	var spin_id := _slots_str(payload, "spin_id")
	if spin_id.is_empty():
		_log.w("Slots: payload without spin_id, ignored")
		return {}
	var result := _slots_str(payload, "result")
	if result != "win" and result != "lose":
		_log.w("Slots: spin %s has result '%s' (want win/lose), ignored" % [spin_id, result.left(16)])
		return {}
	var raw: Variant = payload.get("symbols")
	var raw_list: Array = raw if raw is Array else []
	if raw_list.size() != 3:
		_log.w("Slots: spin %s does not have exactly 3 symbols, ignored" % spin_id)
		return {}
	var symbols := PackedStringArray()
	for v: Variant in raw_list:
		var id := ""
		if v is String:
			id = v
		if not SLOTS_SYMBOLS.has(id):
			_log.w("Slots: spin %s has an unknown symbol, ignored" % spin_id)
			return {}
		symbols.append(id)
	var three: bool = symbols[0] == symbols[1] and symbols[1] == symbols[2]
	if three != (result == "win"):
		_log.w("Slots: spin %s symbols %s do not match result '%s', ignored" % [spin_id, ",".join(symbols), result])
		return {}
	return {
		"spin_id": spin_id,
		"result": result,
		"symbols": symbols,
		"user_id": _slots_str(payload, "user_id"),
		"user_login": _slots_str(payload, "user_login"),
		"user_name": _slots_str(payload, "user_name"),
		"unit_name": _slots_str(payload, "unit_name"),
		"bet": _slots_int(payload, "bet"),
		"payout": _slots_int(payload, "payout"),
		"new_balance": _slots_int(payload, "new_balance"),
		"created_at": _slots_str(payload, "created_at"),
	}


static func _slots_str(d: Dictionary, key: String) -> String:
	var v: Variant = d.get(key)
	if v is String:
		var text: String = v
		return text.strip_edges()
	if v is int or v is float:
		return str(int(v))
	return ""


## JSON numbers arrive as floats; anything non-numeric counts as 0.
static func _slots_int(d: Dictionary, key: String) -> int:
	var v: Variant = d.get(key)
	if v is int or v is float:
		return int(v)
	if v is String:
		var text: String = v
		if text.is_valid_int():
			return text.to_int()
	return 0


## Why a spin is too old to animate, or "" to play it. `ctx` comes from the
## relay (RSNivekRelay.slots_spun): replay (bool, delivered while catching up,
## before "ready"), ts (float, unix time of the relay event's server timestamp,
## -1.0 if absent) and newest_ts (float, newest server ts seen on the
## connection, -1.0 if none; for a replay, the newest of the whole backlog,
## since the relay holds replayed spins until "ready"). `now` is the local clock.
##   - Any spin: dropped if the relay logged it more than SLOTS_MAX_AGE_S after
##     its created_at. Both are nivek server times, so the PC clock can't skew it.
##   - Live spin (after "ready"): otherwise fresh. The local clock is NOT used,
##     so a PC clock running fast or slow can't drop or keep it.
##   - Replayed spin: dropped if it has no usable timestamp (ts, else
##     created_at), or is more than SLOTS_MAX_AGE_S older than newest_ts (server
##     to server), or than `now`. The local clock is the last resort for a
##     backlog with nothing newer in it (e.g. one old spin after a restart).
## Timestamps in the future (clock skew) are never a reason to drop.
static func slots_stale_reason(created_at: String, ctx: Dictionary, now: float) -> String:
	var created := slots_parse_time(created_at)
	var ts := float(ctx.get("ts", -1.0))
	if created >= 0.0 and ts >= 0.0 and ts - created > SLOTS_MAX_AGE_S:
		return "was relayed %.0f s after it was created" % (ts - created)
	if ctx.get("replay", false) != true:
		return ""
	var t := ts if ts >= 0.0 else created
	if t < 0.0:
		return "was replayed without a usable ts or created_at"
	var newest := float(ctx.get("newest_ts", -1.0))
	if newest >= 0.0 and newest - t > SLOTS_MAX_AGE_S:
		return "was replayed %.0f s older than the newest relay event" % (newest - t)
	if now - t > SLOTS_MAX_AGE_S:
		return "was replayed %.0f s old by the local clock" % (now - t)
	return ""


## Unix time of an RFC 3339 timestamp such as "2026-12-05T20:15:00Z" (optional
## fractional seconds; "Z", "+hh:mm" or no offset, the last read as UTC), or
## -1.0 if it can't be parsed. The string is matched and range-checked first,
## and only a canonical "YYYY-MM-DDTHH:MM:SS" goes to
## Time.get_unix_time_from_datetime_string, which raises an engine error on bad
## input instead of returning a value we could check.
static func slots_parse_time(s: String) -> float:
	if _slots_time_re == null:
		_slots_time_re = RegEx.create_from_string(
			"^([0-9]{4})-([0-9]{2})-([0-9]{2})[Tt ]([0-9]{2}):([0-9]{2}):([0-9]{2})([.][0-9]+)?([Zz]|[+-][0-9]{2}:?[0-9]{2})?$")
	var m := _slots_time_re.search(s.strip_edges())
	if m == null:
		return -1.0
	var year := m.get_string(1).to_int()
	var month := m.get_string(2).to_int()
	var day := m.get_string(3).to_int()
	var hour := m.get_string(4).to_int()
	var minute := m.get_string(5).to_int()
	var second := m.get_string(6).to_int()
	if year < 1970 or month < 1 or month > 12 or hour > 23 or minute > 59 or second > 59:
		return -1.0
	var month_days: Array[int] = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
	var max_day: int = month_days[month - 1]
	if month == 2 and ((year % 4 == 0 and year % 100 != 0) or year % 400 == 0):
		max_day = 29
	if day < 1 or day > max_day:
		return -1.0
	var canonical := "%04d-%02d-%02dT%02d:%02d:%02d" % [year, month, day, hour, minute, second]
	var unix := float(Time.get_unix_time_from_datetime_string(canonical))
	var frac := m.get_string(7)
	if not frac.is_empty():
		unix += ("0" + frac).to_float()
	var tz := m.get_string(8)
	if tz.length() > 1: # "+hh:mm" / "-hhmm"; "Z" or none is already UTC
		var digits := tz.substr(1).replace(":", "")
		var offset := digits.substr(0, 2).to_int() * 3600 + digits.substr(2, 2).to_int() * 60
		var direction := 1 if tz.begins_with("+") else -1
		unix -= float(direction * offset)
	return unix


## Drops control and bidi-override characters, trims, and cuts to max_len
## characters with an ellipsis. Used for user_name and unit_name.
static func slots_clean_text(s: String, max_len: int = SLOTS_TEXT_MAX) -> String:
	var out := ""
	for ch: String in s:
		var u: int = ch.unicode_at(0)
		if u < 32 or u == 127 or (u >= 0x80 and u <= 0x9f) \
				or (u >= 0x200b and u <= 0x200f) or (u >= 0x202a and u <= 0x202e) \
				or (u >= 0x2066 and u <= 0x2069):
			continue
		out += ch
	out = out.strip_edges()
	if out.length() > max_len:
		out = out.left(max_len - 1).strip_edges() + "…"
	return out


## Animates one parsed spin (see slots_parse). Queue of one: a spin that
## arrives while another is playing waits for it; if one is already waiting, the
## newer spin replaces it (slots_dropped), so the corner shows the latest result
## rather than working through a backlog. Only the animation is lost, never coins.
func slots_spin(data: Dictionary) -> void:
	if is_slots_running():
		if is_slots_queued():
			slots_dropped += 1
			_log.i("Slots: spin %s replaced in the queue by spin %s" % [slots_pending_spin_id(), data["spin_id"]])
		else:
			_log.i("Slots: spin %s queued after the current one" % data["spin_id"])
		_slots_pending = data
		return
	if is_slots_queued():
		# The running layer was freed from outside before it finished, so its
		# pending spin was never started. The newer spin wins, as above.
		slots_dropped += 1
		_slots_pending = {}
	_slots_start(data)


## One run: a CanvasLayer (group SLOTS_GROUP, layer SLOTS_LAYER, metas
## slots_result / slots_symbols / slots_spin_id / slots_tier) holding the panel. Every tween
## belongs to a node under the layer, so freeing the layer (or the whole scene)
## stops everything; the last tween step frees the layer and starts the pending
## spin. All Controls ignore the mouse and none joins "UI", so it's click-through.
## Sounds (sfx_slots_spin, sfx_slots_win) and the win-only back-light and
## sparkles (slots_glow, slots_sparkles) live under the same layer. A big win or
## jackpot (slots_tier, SLOTS_TIERS) celebrates longer and adds a banner
## (lb_slots_jackpot), coins (slots_coins), for the jackpot a coin rain over the
## whole screen (slots_coin_rain) and rainbow lights, and repeats the jingle.
func _slots_start(data: Dictionary) -> void:
	slots_runs += 1
	_slots_load_sfx()
	var k := slots_seconds_scale if slots_seconds_scale > 0.0 else 1.0
	var spin_id: String = data["spin_id"]
	_slots_t0_usec = Time.get_ticks_usec()
	slots_marks = {"spin_id": spin_id}
	var result: String = data["result"]
	var win := result == "win"
	var symbols: PackedStringArray = data["symbols"]
	var tier := slots_tier(symbols) if win else SLOTS_TIER_WIN
	var look: Dictionary = SLOTS_TIERS[tier]
	var who := slots_clean_text(str(data["user_name"]))
	if who.is_empty():
		who = slots_clean_text(str(data["user_login"]))
	# Viewer credit when the spin starts on screen (as for paid effects), so a
	# hidden, stale, duplicate or replaced spin gets none. Doesn't say who won.
	if RS.thanks:
		RS.thanks.credit(RSThanks.KIND_SLOTS, who)
	if who.is_empty():
		who = "Someone"
	var unit := slots_clean_text(str(data["unit_name"]))
	if unit.is_empty():
		unit = "coins"
	var bet: int = data["bet"]
	var payout: int = data["payout"]

	var layer := CanvasLayer.new()
	layer.name = "SlotsLayer"
	layer.layer = SLOTS_LAYER
	layer.add_to_group(SLOTS_GROUP)
	layer.set_meta("slots_result", result)
	layer.set_meta("slots_symbols", symbols)
	layer.set_meta("slots_spin_id", spin_id)
	layer.set_meta("slots_tier", tier)
	add_child(layer)
	_slots_layer = layer

	# Fixed size at 1080p and up; shrunk (inset included) to fit a smaller
	# viewport. Same place for wins and losses (see slots_layout).
	var vp := get_viewport().get_visible_rect().size
	var layout := slots_layout(vp)
	var fit: float = layout["fit"]
	var shown: Rect2 = layout["panel"]
	var x_shown := shown.position.x
	var x_hidden := vp.x + 4.0

	var root := Panel.new()
	root.name = "Slots"
	root.mouse_filter = Control.MOUSE_FILTER_IGNORE
	root.size = SLOTS_SIZE
	root.scale = Vector2(fit, fit)
	root.position = Vector2(x_hidden, shown.position.y)
	root.modulate.a = 0.0
	var style := StyleBoxFlat.new()
	style.bg_color = Color(0.05, 0.05, 0.08, 0.78)
	style.set_corner_radius_all(_slots_px(SLOTS_CORNER_PX))
	style.set_border_width_all(_slots_px(SLOTS_BORDER_PX))
	style.border_color = Color(1.0, 1.0, 1.0, 0.18)
	root.add_theme_stylebox_override("panel", style)
	# Jackpot only: coins falling across the whole screen, behind the panel.
	var rain: CPUParticles2D = null
	if win and int(look["rain"]) > 0:
		rain = _slots_coin_rain(int(look["rain"]), vp)
		layer.add_child(rain)
	layer.add_child(root)

	# Win only: back-light (drawn behind the panel) and sparkles (over it), both
	# children of the panel so they slide, scale and fade with it. Invisible /
	# not emitting until the reveal (_slots_win_fx).
	var backlight: TextureRect = null
	var emitters: Array[CPUParticles2D] = []
	if win:
		backlight = _slots_backlight(look["glow"])
		root.add_child(backlight)
		emitters.append(_slots_sparkles(int(look["sparkles"])))
		if int(look["coins"]) > 0:
			emitters.append(_slots_coins(int(look["coins"])))

	# Gold border over the panel, invisible until a win pulses it (added below).
	var glow := Panel.new()
	glow.name = "glow"
	glow.mouse_filter = Control.MOUSE_FILTER_IGNORE
	glow.size = SLOTS_SIZE
	glow.modulate.a = 0.0
	var glow_style := StyleBoxFlat.new()
	glow_style.draw_center = false
	glow_style.set_corner_radius_all(_slots_px(SLOTS_CORNER_PX))
	glow_style.set_border_width_all(_slots_px(SLOTS_GOLD_BORDER_PX))
	# White under the rainbow, which tints the whole node (_slots_rainbow).
	glow_style.border_color = Color.WHITE if look["rainbow"] else look["color"]
	glow.add_theme_stylebox_override("panel", glow_style)

	var reels := Control.new()
	reels.name = "reels"
	reels.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var reels_w := 3.0 * SLOTS_REEL_SIZE.x + 2.0 * SLOTS_REEL_GAP
	reels.position = Vector2((SLOTS_SIZE.x - reels_w) / 2.0, SLOTS_REELS_Y)
	reels.size = Vector2(reels_w, SLOTS_REEL_SIZE.y)
	reels.pivot_offset = reels.size / 2.0
	root.add_child(reels)
	for i in 3:
		var reel := SlotsReel.new()
		reel.name = "reel_%d" % (i + 1)
		reel.position = Vector2(i * (SLOTS_REEL_SIZE.x + SLOTS_REEL_GAP), 0.0)
		reel.size = SLOTS_REEL_SIZE
		var stop_s: float = SLOTS_REEL_STOPS[i]
		var n := maxi(3, int(stop_s * SLOTS_SPIN_RATE))
		reel.strip = _slots_strip(n, symbols[i])
		reels.add_child(reel)
		# Fast at first, easing out onto strip[n], the real symbol.
		var spin := reel.create_tween()
		spin.tween_property(reel, "scroll", float(n), stop_s * k) \
			.set_trans(Tween.TRANS_QUART).set_ease(Tween.EASE_OUT)
		spin.tween_callback(_slots_mark.bind(spin_id, "reel_%d" % (i + 1)))

	var text_w := SLOTS_SIZE.x - 2.0 * SLOTS_TEXT_PAD
	var lb_name := _slots_label("lb_slots_name", who, _slots_px(SLOTS_FONT_PX), Color.WHITE)
	lb_name.position = Vector2(SLOTS_TEXT_PAD, SLOTS_NAME_Y)
	lb_name.size = Vector2(text_w, SLOTS_LABEL_H)
	root.add_child(lb_name)
	var lb_amount := _slots_label("lb_slots_amount", "", _slots_px(SLOTS_FONT_PX), Color.WHITE)
	lb_amount.position = Vector2(SLOTS_TEXT_PAD, SLOTS_REELS_Y + SLOTS_REEL_SIZE.y)
	lb_amount.size = Vector2(text_w, SLOTS_LABEL_H)
	lb_amount.modulate.a = 0.0
	root.add_child(lb_amount)
	root.add_child(glow) # so the gold border draws over the reels and text
	for p: CPUParticles2D in emitters:
		root.add_child(p) # over everything
	if rain:
		emitters.append(rain) # started and stopped with the others
	# Big win / jackpot: a banner right under the panel, on the back-light.
	var title: String = look["title"]
	var lb_banner: Label = null
	if win and not title.is_empty():
		lb_banner = _slots_label("lb_slots_jackpot", title, _slots_px(SLOTS_BANNER_FONT_PX),
			Color.WHITE if look["rainbow"] else look["color"])
		lb_banner.position = Vector2(0.0, SLOTS_SIZE.y + SLOTS_BANNER_GAP)
		lb_banner.size = Vector2(SLOTS_SIZE.x, SLOTS_BANNER_H)
		lb_banner.modulate.a = 0.0
		root.add_child(lb_banner)

	# One player per sound, owned by the layer: _slots_finish stops them and
	# freeing the layer (end of run, or from outside) stops and frees them too.
	# Effects bus (RSSfx; scaled by the "Effects volume" slider) at
	# SLOTS_SFX_VOLUME_DB, relative to the other effects, times the slots volume
	# setting (slots_sfx_db). A null stream gives a player that never starts, and
	# with the slots sound off nothing is played (_slots_play).
	var sfx_db := slots_sfx_db(RS.settings.slots_volume_percent)
	var sfx_spin := RSSfx.make_player("sfx_slots_spin", _slots_spin_sfx, sfx_db)
	layer.add_child(sfx_spin)
	var sfx_win: AudioStreamPlayer = null
	if win:
		sfx_win = RSSfx.make_player("sfx_slots_win", _slots_win_sfx, sfx_db)
		layer.add_child(sfx_win)
	# The reels start now. spin.ogg is started in full at SLOTS_SFX_SPIN_AT, so
	# its baked clunks (SLOTS_SFX_CLUNKS) land on SLOTS_REEL_STOPS at k = 1 (the
	# sound is not stretched when tests shorten the timeline). Before that, the
	# lead-in plays only the clunk-free start of the same file. One player, so
	# a run never has two slots sounds at once. Counted once per run.
	if is_slots_sound_on():
		slots_spin_sfx_plays += 1
	var sfx_tw := layer.create_tween()
	var lead_in := minf(SLOTS_SFX_LEAD_IN_S, SLOTS_SFX_SPIN_AT)
	if lead_in > 0.0:
		_slots_play(sfx_spin)
		_slots_mark(spin_id, "lead_in")
		sfx_tw.tween_interval(lead_in * k)
		sfx_tw.tween_callback(_slots_spin_lead_cut.bind(sfx_spin, spin_id))
	if SLOTS_SFX_SPIN_AT > lead_in:
		sfx_tw.tween_interval((SLOTS_SFX_SPIN_AT - lead_in) * k)
	sfx_tw.tween_callback(_slots_spin_sfx_start.bind(sfx_spin, spin_id))
	if win:
		# Big win / jackpot: the jingle again, higher each time. Same player, so
		# there is still only one slots sound at once.
		for encore: Array in look["encores"]:
			var enc_tw := layer.create_tween()
			enc_tw.tween_interval((SLOTS_REVEAL + float(encore[0])) * k)
			enc_tw.tween_callback(_slots_encore.bind(sfx_win, float(encore[1])))

	var tw := layer.create_tween()
	tw.tween_property(root, "position:x", x_shown, SLOTS_IN * k) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.parallel().tween_property(root, "modulate:a", 1.0, SLOTS_IN * k)
	tw.tween_interval((SLOTS_REVEAL - SLOTS_IN) * k)
	tw.tween_callback(_slots_mark.bind(spin_id, "reveal"))
	if win:
		tw.tween_callback(_slots_reveal.bind(lb_name, lb_amount, "%s won!" % who,
			slots_amount_text(payout, unit), look["color"]))
		tw.tween_callback(_slots_win_fx.bind(sfx_spin, sfx_win, emitters))
		tw.tween_callback(_slots_mark.bind(spin_id, "win_fx"))
		var flash_s: float = look["flash_s"]
		var hold_s: float = look["hold_s"]
		var pulses: int = look["pulses"]
		var breaths: int = look["breaths"]
		if tier != SLOTS_TIER_WIN:
			var pop := reels.create_tween()
			pop.tween_interval(SLOTS_REVEAL * k)
			pop.tween_property(reels, "scale", Vector2.ONE * SLOTS_REEL_POP, 0.15 * k)
			pop.tween_interval(maxf(flash_s - 0.3, 0.0) * k)
			pop.tween_property(reels, "scale", Vector2.ONE, 0.15 * k)
		if look["rainbow"]:
			var hue_tw := glow.create_tween()
			hue_tw.tween_interval(SLOTS_REVEAL * k)
			hue_tw.tween_method(_slots_rainbow.bind([glow, backlight, lb_banner]),
				0.0, (flash_s + hold_s) / SLOTS_RAINBOW_S, (flash_s + hold_s) * k)
		# The pulses (three on an ordinary win): border, back-light and reels up,
		# then back down.
		var step := flash_s / (2.0 * pulses) * k
		for p in pulses:
			tw.tween_property(glow, "modulate:a", 1.0, step)
			tw.parallel().tween_property(reels, "modulate", Color(1.5, 1.4, 0.9), step)
			tw.parallel().tween_property(backlight, "modulate:a", 1.0, step)
			if p == 0:
				tw.parallel().tween_property(lb_amount, "modulate:a", 1.0, step)
				if lb_banner:
					tw.parallel().tween_property(lb_banner, "modulate:a", 1.0, step)
			tw.tween_property(glow, "modulate:a", 0.35, step)
			tw.parallel().tween_property(reels, "modulate", Color.WHITE, step)
			tw.parallel().tween_property(backlight, "modulate:a", 0.6, step)
		# Hold: the back-light breathes (twice on an ordinary win).
		var breath := hold_s / (2.0 * breaths) * k
		for _b in breaths:
			tw.tween_property(backlight, "modulate:a", 0.9, breath) \
				.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
			tw.tween_property(backlight, "modulate:a", 0.6, breath) \
				.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		# No new particles during the fade-out; live ones fade with the panel (the
		# coin rain has its own fade below) and are freed with the layer.
		for p: CPUParticles2D in emitters:
			tw.tween_callback(p.set.bind(&"emitting", false))
	else:
		var lost := "-%d %s" % [bet, unit] if bet > 0 else ""
		tw.tween_callback(_slots_reveal.bind(lb_name, lb_amount, who, lost, Color(0.78, 0.78, 0.82)))
		tw.tween_property(reels, "modulate", Color(0.55, 0.55, 0.6), SLOTS_LOSE_DIM * k)
		tw.parallel().tween_property(lb_amount, "modulate:a", 0.85, SLOTS_LOSE_DIM * k)
		tw.tween_interval(SLOTS_LOSE_HOLD * k)
	tw.tween_property(root, "modulate:a", 0.0, SLOTS_OUT * k)
	if rain:
		tw.parallel().tween_property(rain, "modulate:a", 0.0, SLOTS_OUT * k)
	tw.tween_callback(_slots_finish.bind(layer))
	_log.i("Slots: run %d, spin %s: %s %s (bet %d, payout %d, tier %d)" % [
		slots_runs, spin_id, who, result, bet, payout, tier])


## Win flourish text for the payload's gross `payout`, matching nivek's chat win
## line: "+200 coins" (bet 10, payout 200), "+0 coins", or "-5 coins" should an
## amount ever be negative.
static func slots_amount_text(amount: int, unit: String) -> String:
	if amount < 0:
		return "-%d %s" % [-amount, unit]
	return "+%d %s" % [amount, unit]


## How far the win back-light (SLOTS_GLOW_SPREAD times the panel, centered on
## it) reaches past each edge of the panel, at fit 1: (144, 64.8) px with the
## defaults.
static func slots_glow_overflow() -> Vector2:
	return SLOTS_SIZE * (SLOTS_GLOW_SPREAD - 1.0) / 2.0


## Gap between the panel and the top / right edges at fit 1: SLOTS_MARGIN, or
## more where the back-light reaches further, so the glow never clips at the
## screen edge. (144, 64.8) px with the defaults. Wins and losses use the same
## inset, so the panel sits in the same place either way.
static func slots_inset() -> Vector2:
	var over := slots_glow_overflow()
	return Vector2(maxf(SLOTS_MARGIN, over.x), maxf(SLOTS_MARGIN, over.y))


## Layout for a viewport of size `vp`: {fit: float, panel: Rect2 (on screen,
## after the slide-in), glow: Rect2 (the win back-light)}. fit is 1 at 1080p
## and shrinks so the panel plus the inset on both sides fits; both rects then
## stay inside the viewport.
static func slots_layout(vp: Vector2) -> Dictionary:
	var inset := slots_inset()
	var fit := 1.0
	if vp.x > 0.0:
		fit = minf(fit, vp.x / (SLOTS_SIZE.x + 2.0 * inset.x))
	if vp.y > 0.0:
		fit = minf(fit, vp.y / (SLOTS_SIZE.y + 2.0 * inset.y))
	var panel := Rect2(Vector2(vp.x - (SLOTS_SIZE.x + inset.x) * fit, inset.y * fit), SLOTS_SIZE * fit)
	var glow := Rect2(panel.position - slots_glow_overflow() * fit, SLOTS_SIZE * SLOTS_GLOW_SPREAD * fit)
	return {"fit": fit, "panel": panel, "glow": glow}


## Tests only (see slots_marks): records `what` for the run of `spin_id`.
func _slots_mark(spin_id: String, what: String) -> void:
	if str(slots_marks.get("spin_id", "")) == spin_id:
		slots_marks[what] = float(Time.get_ticks_usec() - _slots_t0_usec) / 1000000.0


## End of the lead-in (tween callback): spin.ogg is cut before its first clunk.
func _slots_spin_lead_cut(sfx_spin: AudioStreamPlayer, spin_id: String) -> void:
	sfx_spin.stop()
	_slots_mark(spin_id, "lead_in_cut")


## Starts a slots player, unless the slots sound is off or at 0 %.
func _slots_play(player: AudioStreamPlayer) -> bool:
	if not is_slots_sound_on():
		return false
	RSSfx.play(player)
	return true


## Big win / jackpot (tween callback): the win jingle from the start again at
## `pitch`.
func _slots_encore(sfx_win: AudioStreamPlayer, pitch: float) -> void:
	sfx_win.pitch_scale = pitch
	if _slots_play(sfx_win):
		slots_encore_sfx_plays += 1


## Jackpot (tween_method): tints the canvas items in `items`; `t` counts trips
## through the hues.
func _slots_rainbow(t: float, items: Array) -> void:
	var tint := Color.from_hsv(fposmod(SLOTS_GOLD.h + t, 1.0), 0.65, 1.0)
	for item: CanvasItem in items:
		item.self_modulate = tint


## SLOTS_SFX_SPIN_AT (tween callback): spin.ogg from the start, so its clunks
## fall on the reel stops.
func _slots_spin_sfx_start(sfx_spin: AudioStreamPlayer, spin_id: String) -> void:
	_slots_play(sfx_spin)
	_slots_mark(spin_id, "spin_sfx")


func _slots_reveal(lb_name: Label, lb_amount: Label, name_text: String, amount_text: String, color: Color) -> void:
	lb_name.text = name_text
	lb_amount.text = amount_text
	lb_amount.add_theme_color_override("font_color", color)


## Win reveal (tween callback, after _slots_reveal): the reel-stop clunks are
## over by now and only the whir's decay is left, so the spin sound is cut to
## keep the jingle clean; then the jingle, and the sparkles (big win / jackpot:
## also the coins) start.
func _slots_win_fx(sfx_spin: AudioStreamPlayer, sfx_win: AudioStreamPlayer, emitters: Array[CPUParticles2D]) -> void:
	sfx_spin.stop()
	if _slots_play(sfx_win):
		slots_win_sfx_plays += 1
	for p: CPUParticles2D in emitters:
		p.emitting = true


## Last step of a run's timeline: free the layer and start the pending spin.
## The layer's sounds are stopped first, so a queued run never starts its spin
## over the tail of the previous one.
func _slots_finish(layer: CanvasLayer) -> void:
	if is_instance_valid(layer):
		for n: Node in layer.find_children("*", "AudioStreamPlayer", false, false):
			(n as AudioStreamPlayer).stop()
		layer.queue_free()
	if _slots_layer == layer:
		_slots_layer = null
	if is_slots_queued():
		var next: Dictionary = _slots_pending
		_slots_pending = {}
		_slots_start(next)


## n + 2 random symbols with the real one at index n, where the reel stops.
func _slots_strip(n: int, last: String) -> PackedStringArray:
	var out := PackedStringArray()
	for _j in n + 2:
		out.append(str(SLOTS_SYMBOLS.pick_random()))
	out[n] = last
	return out


## Small centered label, outlined like the event alerts, click-through.
func _slots_label(node_name: String, text: String, font_size: int, color: Color) -> Label:
	var lb := Label.new()
	lb.name = node_name
	lb.text = text
	lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lb.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	lb.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	lb.clip_text = true
	lb.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lb.add_theme_font_size_override("font_size", font_size)
	lb.add_theme_color_override("font_color", color)
	lb.add_theme_color_override("font_outline_color", Color.BLACK)
	lb.add_theme_constant_override("outline_size", _slots_px(SLOTS_OUTLINE_PX))
	return lb


## A base pixel size times SLOTS_SCALE_UP, rounded (at least 1).
static func _slots_px(base: float) -> int:
	return maxi(1, roundi(base * SLOTS_SCALE_UP))


## Loads spin.ogg / win.ogg once; a missing one is retried on the next run.
## A sound that can't be loaded is logged and the run plays without it.
func _slots_load_sfx() -> void:
	if _slots_sfx_loaded:
		return
	# RSSfx.load_stream: imported stream, else the .ogg decoded directly.
	if _slots_spin_sfx == null:
		_slots_spin_sfx = RSSfx.load_stream(SLOTS_SFX_SPIN)
		if _slots_spin_sfx == null:
			_log.w("Slots: could not load %s, playing without it" % SLOTS_SFX_SPIN)
	if _slots_win_sfx == null:
		_slots_win_sfx = RSSfx.load_stream(SLOTS_SFX_WIN)
		if _slots_win_sfx == null:
			_log.w("Slots: could not load %s, playing without it" % SLOTS_SFX_WIN)
	_slots_sfx_loaded = _slots_spin_sfx != null and _slots_win_sfx != null


## Additive blending for the back-light and the sparkles.
static func _slots_add_material() -> CanvasItemMaterial:
	var mat := CanvasItemMaterial.new()
	mat.blend_mode = CanvasItemMaterial.BLEND_MODE_ADD
	return mat


## Procedural radial gradient (GradientTexture2D, FILL_RADIAL), `px` square.
static func _slots_radial(px: int, offsets: PackedFloat32Array, colors: PackedColorArray) -> GradientTexture2D:
	var grad := Gradient.new()
	grad.offsets = offsets
	grad.colors = colors
	var tex := GradientTexture2D.new()
	tex.gradient = grad
	tex.fill = GradientTexture2D.FILL_RADIAL
	tex.fill_from = Vector2(0.5, 0.5)
	tex.fill_to = Vector2(1.0, 0.5) # radius = half the texture
	tex.width = px
	tex.height = px
	return tex


## Win back-light "slots_glow": a radial glow of colour `c` (warm gold on an
## ordinary win), SLOTS_GLOW_SPREAD times the
## panel size, centered on it and drawn behind it (show_behind_parent). Starts
## transparent; the win timeline pulses it. The panel is placed with
## slots_inset() so the whole glow stays on screen.
func _slots_backlight(c: Color) -> TextureRect:
	var rect := TextureRect.new()
	rect.name = "slots_glow"
	rect.mouse_filter = Control.MOUSE_FILTER_IGNORE
	rect.show_behind_parent = true
	rect.texture = _slots_radial(128,
		PackedFloat32Array([0.0, 0.55, 1.0]),
		PackedColorArray([Color(c, 0.85), Color(c, 0.45), Color(c, 0.0)]))
	rect.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	rect.stretch_mode = TextureRect.STRETCH_SCALE
	rect.size = SLOTS_SIZE * SLOTS_GLOW_SPREAD
	rect.position = -slots_glow_overflow()
	rect.material = _slots_add_material()
	rect.modulate.a = 0.0
	return rect


## Win sparkles "slots_sparkles": gold and white dots from a rectangle the size
## of the panel, drifting outwards and floating up. Not emitting until the
## reveal; local coordinates, so they follow the panel's position, fit scale and
## fade. Freed with the layer.
func _slots_sparkles(amount: int) -> CPUParticles2D:
	var p := CPUParticles2D.new()
	p.name = "slots_sparkles"
	p.emitting = false
	p.amount = amount
	p.lifetime = SLOTS_SPARKLE_LIFETIME
	p.lifetime_randomness = 0.3
	p.one_shot = false
	p.local_coords = true
	p.texture = _slots_radial(16,
		PackedFloat32Array([0.0, 0.3, 1.0]),
		PackedColorArray([Color.WHITE, Color(1.0, 1.0, 1.0, 0.7), Color(1.0, 1.0, 1.0, 0.0)]))
	p.material = _slots_add_material()
	p.position = SLOTS_SIZE / 2.0
	p.emission_shape = CPUParticles2D.EMISSION_SHAPE_RECTANGLE
	p.emission_rect_extents = SLOTS_SIZE / 2.0
	p.direction = Vector2(0.0, -1.0)
	p.spread = 180.0
	p.gravity = Vector2(0.0, -20.0 * SLOTS_SCALE_UP) # float up gently
	p.initial_velocity_min = 15.0 * SLOTS_SCALE_UP
	p.initial_velocity_max = 45.0 * SLOTS_SCALE_UP
	p.damping_min = 10.0 * SLOTS_SCALE_UP
	p.damping_max = 20.0 * SLOTS_SCALE_UP
	p.scale_amount_min = 0.35 * SLOTS_SCALE_UP
	p.scale_amount_max = 0.8 * SLOTS_SCALE_UP
	# Each sparkle picks a colour between gold and white, then fades in and out.
	var tint := Gradient.new()
	tint.offsets = PackedFloat32Array([0.0, 1.0])
	tint.colors = PackedColorArray([SLOTS_GOLD, Color.WHITE])
	p.color_initial_ramp = tint
	var fade := Gradient.new()
	fade.offsets = PackedFloat32Array([0.0, 0.15, 0.6, 1.0])
	fade.colors = PackedColorArray([Color(1.0, 1.0, 1.0, 0.0), Color.WHITE, Color.WHITE, Color(1.0, 1.0, 1.0, 0.0)])
	p.color_ramp = fade
	return p


## A stopped emitter of round gold coins (procedural texture, normal blending):
## what "slots_coins" and "slots_coin_rain" share.
func _slots_coin_emitter(node_name: String, amount: int, lifetime: float) -> CPUParticles2D:
	var p := CPUParticles2D.new()
	p.name = node_name
	p.emitting = false
	p.amount = amount
	p.lifetime = lifetime
	p.lifetime_randomness = 0.2
	p.local_coords = true
	p.texture = _slots_radial(24,
		PackedFloat32Array([0.0, 0.6, 0.7, 0.9, 1.0]),
		PackedColorArray([Color("fff0a8"), SLOTS_GOLD, Color("b8860b"), Color("b8860b"), Color("b8860b", 0.0)]))
	p.emission_shape = CPUParticles2D.EMISSION_SHAPE_RECTANGLE
	return p


## Big win / jackpot "slots_coins": coins thrown up from the panel that fall
## back past it. Child of the panel, so it scales and fades with it.
func _slots_coins(amount: int) -> CPUParticles2D:
	var p := _slots_coin_emitter("slots_coins", amount, SLOTS_COIN_LIFETIME)
	p.position = SLOTS_SIZE / 2.0
	p.emission_rect_extents = Vector2(SLOTS_SIZE.x * 0.4, SLOTS_SIZE.y * 0.1)
	p.direction = Vector2(0.0, -1.0)
	p.spread = 50.0
	p.gravity = Vector2(0.0, 220.0 * SLOTS_SCALE_UP)
	p.initial_velocity_min = 70.0 * SLOTS_SCALE_UP
	p.initial_velocity_max = 140.0 * SLOTS_SCALE_UP
	p.scale_amount_min = 0.3 * SLOTS_SCALE_UP
	p.scale_amount_max = 0.5 * SLOTS_SCALE_UP
	return p


## Jackpot "slots_coin_rain": coins falling from just above the top edge across
## the whole viewport `vp`, reaching the bottom within their lifetime at any
## size (speeds scale with the height). Child of the layer, not of the panel.
func _slots_coin_rain(amount: int, vp: Vector2) -> CPUParticles2D:
	var s := vp.y / 1080.0
	var p := _slots_coin_emitter("slots_coin_rain", amount, SLOTS_RAIN_LIFETIME)
	p.position = Vector2(vp.x / 2.0, -30.0 * s)
	p.emission_rect_extents = Vector2(vp.x / 2.0, 10.0 * s)
	p.direction = Vector2(0.0, 1.0)
	p.spread = 5.0
	p.gravity = Vector2(0.0, 500.0 * s)
	p.initial_velocity_min = 250.0 * s
	p.initial_velocity_max = 420.0 * s
	p.scale_amount_min = 0.9 * s
	p.scale_amount_max = 1.8 * s
	return p


## One reel of the slots widget: a clipped dark cell that scrolls a strip of
## symbols downwards (`scroll` counts symbols; strip[i] is centered when
## scroll == i). Symbols are drawn from primitives and the fallback font, so
## nothing depends on emoji fonts or image files (same on Windows and Linux).
class SlotsReel extends Control:
	var strip := PackedStringArray()
	var scroll := 0.0:
		set(v):
			scroll = v
			queue_redraw()

	func _init() -> void:
		mouse_filter = Control.MOUSE_FILTER_IGNORE
		clip_contents = true

	func _draw() -> void:
		draw_rect(Rect2(Vector2.ZERO, size), Color(0.0, 0.0, 0.0, 0.5))
		if strip.is_empty():
			return
		var i := int(floorf(scroll))
		var f := scroll - float(i)
		var c := size / 2.0
		var s := minf(size.x, size.y) * 0.85
		# The centered symbol moves down as scroll grows; the next comes from above.
		_draw_symbol(strip[posmod(i, strip.size())], c + Vector2(0.0, f * size.y), s)
		_draw_symbol(strip[posmod(i + 1, strip.size())], c + Vector2(0.0, (f - 1.0) * size.y), s)

	func _draw_symbol(id: String, c: Vector2, s: float) -> void:
		match id:
			"cherry":
				var stem := Color("3aa34a")
				var top := c + Vector2(0.1, -0.4) * s
				var w := maxf(1.0, s * 0.05)
				draw_line(c + Vector2(-0.18, 0.1) * s, top, stem, w, true)
				draw_line(c + Vector2(0.18, 0.14) * s, top, stem, w, true)
				draw_circle(c + Vector2(-0.18, 0.2) * s, s * 0.17, Color("e0262f"))
				draw_circle(c + Vector2(0.18, 0.24) * s, s * 0.17, Color("c41d29"))
			"lemon":
				var lemon_pts := PackedVector2Array()
				for j in 20:
					var a := TAU * float(j) / 20.0
					lemon_pts.append(c + Vector2(cos(a) * 0.36, sin(a) * 0.25) * s)
				draw_colored_polygon(lemon_pts, Color("f5d90a"))
				draw_circle(c + Vector2(-0.37, 0.0) * s, s * 0.06, Color("e0c000"))
				draw_circle(c + Vector2(0.37, 0.0) * s, s * 0.06, Color("e0c000"))
			"bell":
				# Dome (half circle) plus a flared skirt: a simple, non-crossing outline.
				var gold := Color("f2b51d")
				var dome := c + Vector2(0.0, -0.08) * s
				var bell_pts := PackedVector2Array()
				for j in 9:
					var a := PI + PI * float(j) / 8.0
					bell_pts.append(dome + Vector2(cos(a), sin(a)) * 0.22 * s)
				bell_pts.append(c + Vector2(0.25, 0.14) * s)
				bell_pts.append(c + Vector2(0.38, 0.28) * s)
				bell_pts.append(c + Vector2(-0.38, 0.28) * s)
				bell_pts.append(c + Vector2(-0.25, 0.14) * s)
				draw_colored_polygon(bell_pts, gold)
				draw_circle(c + Vector2(0.0, -0.32) * s, s * 0.05, gold)
				draw_circle(c + Vector2(0.0, 0.33) * s, s * 0.07, Color("b8860b"))
			"star":
				var star_pts := PackedVector2Array()
				for j in 10:
					var a := -PI / 2.0 + PI * float(j) / 5.0
					var radius := 0.44 if j % 2 == 0 else 0.19
					star_pts.append(c + Vector2(cos(a), sin(a)) * radius * s)
				draw_colored_polygon(star_pts, Color("ffc928"))
			"seven":
				_draw_text("7", c, s * 0.95, Color("e3242b"))
			"bar":
				var bar_rect := Rect2(c - Vector2(0.42, 0.2) * s, Vector2(0.84, 0.4) * s)
				draw_rect(bar_rect, Color("1b1b24"))
				draw_rect(bar_rect, Color("e8e8e8"), false, maxf(1.0, s * 0.04))
				_draw_text("BAR", c, s * 0.3, Color.WHITE)

	func _draw_text(text: String, c: Vector2, px: float, color: Color) -> void:
		var font: Font = ThemeDB.fallback_font
		if font == null:
			return
		var fs := maxi(1, int(px))
		var w := font.get_string_size(text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs).x
		var base := Vector2(c.x - w / 2.0, c.y + (font.get_ascent(fs) - font.get_descent(fs)) / 2.0)
		draw_string_outline(font, base, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, maxi(1, int(fs * 0.12)), Color(0.0, 0.0, 0.0, 0.8))
		draw_string(font, base, text, HORIZONTAL_ALIGNMENT_LEFT, -1, fs, color)
#endregion
