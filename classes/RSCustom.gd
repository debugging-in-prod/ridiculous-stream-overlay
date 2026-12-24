extends Node
class_name RSCustom

static var _log: TwitchLogger = TwitchLogger.new(&"RSCustom")

# Kevin's OBS scene/source/filter names are settings now (RSSettings
# OBS_NAME_DEFAULTS, read through _obs_name); the actions using them stay
# behind kevin_channel_extras.
# const STREAM_OVERLAY_VIDEOS = "Overlay Videos"

# "Jumpscare woman" Bits reward (see jumpscare_woman): a centered image plus a
# scream, both cut after JUMPSCARE_WOMAN_SECONDS. Assets live under res://local_res.
const JUMPSCARE_WOMAN_IMAGE := "res://local_res/scary-face-scaled.jpg"
const JUMPSCARE_WOMAN_SFX := "res://local_res/scream-clipped.ogg"
const JUMPSCARE_WOMAN_SECONDS := 1
# Head start the scream gets before the image is shown, to hide its output
# latency. Bump this up if the sound still trails, down if it now leads.
const JUMPSCARE_WOMAN_AUDIO_LEAD := 0.05
# Paid jumpscares (power-up "jumpscare", SKU "jumpscare_woman") share one queue
# (jumpscare_queue): a purchase while one is showing waits its turn instead of
# being swallowed by the visible guard.
# Cap 5 waiting applies to cosmetic triggers only: both jumpscare entries are
# paid, so a purchase past the cap still queues (jumpscare_queue.over_cap, info
# log) and every scare bought plays, ~1.35 s apart (1.05 s show + 0.3 s gap).
# The waiting scares are saved in the paid ledger (RSPaidLedger, see
# _save_paid_ledger) and put back into the queue at start, so a quit or crash
# doesn't lose them.
const JUMPSCARE_QUEUE_CAP := 5
# Pause between queued scares: long enough for the face to clear and the scream
# to stop, so back-to-back purchases read as separate scares rather than one
# long flicker; short enough to keep the backlog moving (~0.3 s of 1.35 s).
const JUMPSCARE_GAP_S := 0.3

# Turn Stream Off: ends the stream through OBS StopStream after the alert
# overlay's 10 s countdown banner (RSAlertOverlay.initialize_stop_streaming;
# no cancel button). A premium Bits effect only, with one opt-in gate (an
# RSSettings bool, default false, NOT kevin_channel_extras): the custom
# Power-up TURN_STREAM_OFF_POWER_UP via the nivek relay, wired like the other
# Power-ups (power_up_effects, on_power_up; paid: paid_seen dedupe by EventSub
# message id), behind turn_stream_off_power_up_enabled, and only for a fresh
# live event (turn_stream_off_stale_reason): a replayed, flagged
# replay/backfill, stale or untimestamped event never ends the stream. No
# channel-point reward, chat command or Extension SKU triggers it.
# Only one countdown at a time: a trigger while the countdown bar is up is
# ignored (turn_stream_off_overlapping), so one StopStream is sent.
# OBS is connected only while the gate is on
# (NoOBSWS.sync_turn_stream_off_connection).
## Custom Power-up (Bits) that ends the stream. Matched exactly
## (case-sensitive, no trimming) against power_up_title.
const TURN_STREAM_OFF_POWER_UP := "Turn Stream Off"
const GATE_TURN_STREAM_OFF_POWER_UP := &"turn_stream_off_power_up_enabled"

# Interactions tab toggles (RSSettings; the config window's "Power-ups" and
# "Effects" sections). Each is an RSEffects entry gate (a bool on RS.settings)
# or, for chat commands, checked at call time (_effect_refused).
## Custom Power-up titles (exact, case-sensitive), each behind its own toggle
## (default off), not kevin_channel_extras.
const MULLION_BEANZ_POWER_UP := "A mullion beanz"
const JUMPSCARE_POWER_UP := "jumpscare"
## "A mullion beanz" Power-up.
const GATE_MULLION_BEANZ_POWER_UP := &"mullion_beanz_power_up_enabled"
## "jumpscare" Power-up AND the jumpscare_woman Extension SKU (one toggle).
const GATE_JUMPSCARE := &"jumpscare_enabled"
## "beans" reward, beans / test_beans SKUs, "!b [n]" (default on).
const GATE_BEANS := &"beans_effect_enabled"
## "Granades!" reward, grenades SKU (default on).
const GATE_GRENADES := &"grenades_effect_enabled"
## "fart" reward, "!fart" (default on).
const GATE_FART := &"fart_effect_enabled"
## The Cheer! reward (default on).
const GATE_CHEER := &"cheer_effect_enabled"
## Public Twitch Extension Bits catalog (M4): SKU -> [banner label, suggested
## Bits]. Every entry is generic (no channel names, OBS sources, local programs
## or channel-specific text), not behind kevin_channel_extras but behind its
## Interactions toggle (GENERIC_EXTENSION_SKU_GATES), paid (paid_seen
## dedupe by Bits transaction id, never queued out by age or cooldown) and
## credited through RSThanks as "A viewer unleashed <label>!". The label is
## on-stream text: it never says buy / spend / purchase / donate. Bits prices
## are set on the products in the Twitch developer console (30-50 Bits); the
## number here is only the documented suggestion (docs/FEATURES.md). The SKU
## strings must match the console products exactly. test_beans is the existing
## "In Development" test product, kept as an alias of beans.
## Built in _build_effects(); a smoke check (extension_catalog_generic) walks
## this list, so a new catalog product goes here and in _build_effects().
const GENERIC_EXTENSION_SKUS := {
	"beans": ["beans", 30],
	"test_beans": ["beans", 30],
	"grenades": ["grenades", 40],
	"jumpscare_woman": ["a jumpscare", 50],
}
## The Interactions toggle (RSSettings bool) each catalog SKU's entry is gated
## by. Every catalog SKU has one; none is GATE_KEVIN.
const GENERIC_EXTENSION_SKU_GATES := {
	"beans": GATE_BEANS,
	"test_beans": GATE_BEANS,
	"grenades": GATE_GRENADES,
	"jumpscare_woman": GATE_JUMPSCARE,
}
## Grenades per grenades SKU purchase (RSPhysicsScene.MAX_GRANADES caps the
## live total at 69).
const EXTENSION_GRENADES := 5
## Fake beans per beans / test_beans SKU purchase (same as "!b 69").
const EXTENSION_BEANS := 69

## Oldest a Turn Stream Off trigger may be (seconds) and still end the stream.
const TURN_STREAM_OFF_MAX_AGE_S := 60.0
## A trigger timestamp further than this in the future (clock skew or a bogus
## value) is refused too.
const TURN_STREAM_OFF_MAX_FUTURE_S := 300.0
## A live relay channel-point redemption more than this many seconds older than
## the newest relay event of the connection (both nivek server times) runs no
## effect (redemption_stale_reason).
const REDEMPTION_MAX_AGE_S := 60.0
## The same cut-off for relay follow alerts (follow_stale_reason).
const FOLLOW_MAX_AGE_S := 60.0
## The same cut-off for relay subs, gift batches, resubs and raids
## (sub_raid_stale_reason; applied by RSMain's router).
const SUB_RAID_MAX_AGE_S := 60.0

# Follow / raid / sub alerts, the "Cheer!" reward and the slot machine widget
# live in RSEventAlerts, RSCheer and RSSlots (RS.event_alerts, RS.cheer,
# RS.slots). These re-exports and the forwarders below keep the old
# RSCustom.X / RS.custom.x names working.
const EVENT_ALERT_GROUP := RSEventAlerts.EVENT_ALERT_GROUP
const EVENT_ALERT_SFX := RSEventAlerts.EVENT_ALERT_SFX
const EVENT_ALERT_LAYER := RSEventAlerts.EVENT_ALERT_LAYER
const EVENT_ALERT_FONT_SIZE := RSEventAlerts.EVENT_ALERT_FONT_SIZE
const EVENT_ALERT_TOP := RSEventAlerts.EVENT_ALERT_TOP
const EVENT_ALERT_SPACING := RSEventAlerts.EVENT_ALERT_SPACING
const EVENT_ALERT_MAX_SLOTS := RSEventAlerts.EVENT_ALERT_MAX_SLOTS
const EVENT_ALERT_FADE := RSEventAlerts.EVENT_ALERT_FADE
const EVENT_ALERT_HOLD := RSEventAlerts.EVENT_ALERT_HOLD
const EVENT_ALERT_COLOR_FOLLOW := RSEventAlerts.EVENT_ALERT_COLOR_FOLLOW
const EVENT_ALERT_COLOR_RAID := RSEventAlerts.EVENT_ALERT_COLOR_RAID
const EVENT_ALERT_COLOR_SUB := RSEventAlerts.EVENT_ALERT_COLOR_SUB

const CHEER_REWARD_TITLE := RSCheer.CHEER_REWARD_TITLE
## !discord posts this followed by RS.settings.discord_url (discord_reply).
const DISCORD_REPLY_PREFIX := "Join Discord: "
## Test hook: when valid, chat lines sent through _chat() (!discord and Kevin's
## channel-specific commands) go here instead of RS.twitcher.chat
## (tests/smoke_all.gd: discord_command, kevin_chat_commands_gated).
var chat_hook: Callable = Callable()
## Test hook: when valid, the actions on Kevin's (configurable) OBS
## scene/source names call it with (action, args) instead of talking to RS.no_obs_ws (no
## OBS in tests). Only reached once the kevin_channel_extras gate passed.
var obs_hook: Callable = Callable()

# ===================== Kevin's channel-specific chat (M2) =====================
# Chat commands that name other streamers or drive Kevin's own OBS sources.
# Gated by kevin_channel_extras (default off), like kevin_reward_effects:
# - listed for !help only while the gate is on (sync_kevin_commands, at connect
#   and when the config checkbox changes);
# - each one refuses at call time while the gate is off (_kevin_refused), which
#   covers the relay's `command` frames and the floating-menu OBS buttons.
# Generic commands (!discord, !b, !g, !laser, !snow, !knock, !quack, ...) are
# available to everyone (_command_specs).
## Command names available only with kevin_channel_extras on.
const KEVIN_CHAT_COMMANDS: Array[String] = ["c_source", "pandano", "toggle_music", "mika", "scawy", "irad"]
## !b variants named after other streamers (chat shout-outs, custom looks).
## With the gate off "!b vex" does what any other non-number word does: nothing.
const KEVIN_BEANS_VARIANTS: Array[String] = ["temptic", "giganzo", "jake", "anihan", "vex", "mrwho"]
## Kevin-only commands / OBS actions refused because the gate was off (read by
## the smoke test).
var kevin_extras_refused: int = 0
## Chat commands (!b, !fart) refused because their Interactions toggle was off
## (read by the smoke test).
var effect_toggle_refused: int = 0
## Kevin's chat commands while listed (empty while the gate is off).
var _kevin_commands: Array[TwitchCommand] = []
## True once add_commands ran (after the Twitch connection).
var _commands_added: bool = false
## Canonical chat command name (nivek's `command`) -> handler
## (_build_relay_commands, on_relay_command).
var relay_commands: Dictionary[String, Callable] = {}
## Relay commands ignored because this overlay doesn't know them (read by the
## smoke test).
var relay_commands_unknown: int = 0
## Test hook: when valid, speak_tts() passes (text, voice_id, volume, pitch,
## rate) here instead of calling DisplayServer.tts_speak (tests/smoke_all.gd,
## effects_volume_tts).
var tts_hook: Callable = Callable()
const CHEER_LAYER := RSCheer.CHEER_LAYER
const CHEER_GROUP := RSCheer.CHEER_GROUP
const CHEER_DROP := RSCheer.CHEER_DROP
const CHEER_STAGGER := RSCheer.CHEER_STAGGER
const CHEER_FALLBACK_SECONDS := RSCheer.CHEER_FALLBACK_SECONDS

const SLOTS_GROUP := RSSlots.SLOTS_GROUP
const SLOTS_LAYER := RSSlots.SLOTS_LAYER
const SLOTS_SCALE_UP := RSSlots.SLOTS_SCALE_UP
const SLOTS_SIZE := RSSlots.SLOTS_SIZE
const SLOTS_MARGIN := RSSlots.SLOTS_MARGIN
const SLOTS_GLOW_SPREAD := RSSlots.SLOTS_GLOW_SPREAD
const SLOTS_SFX_VOLUME_DB := RSSlots.SLOTS_SFX_VOLUME_DB
const SLOTS_SYMBOLS := RSSlots.SLOTS_SYMBOLS
const SLOTS_MAX_AGE_S := RSSlots.SLOTS_MAX_AGE_S
const SLOTS_SEEN_CAP := RSSlots.SLOTS_SEEN_CAP
const SLOTS_TEXT_MAX := RSSlots.SLOTS_TEXT_MAX
const SLOTS_REVEAL := RSSlots.SLOTS_REVEAL

@export var video_player: VideoStreamPlayer
@export var jumpscare_image: TextureRect
@export var jumpscare_sfx: AudioStreamPlayer
@export var file_dialog: FileDialog

## Forwarded to RS.event_alerts (RSEventAlerts).
var event_alert_sfx_plays: int:
	get: return RS.event_alerts.event_alert_sfx_plays
	set(v): RS.event_alerts.event_alert_sfx_plays = v

## Forwarded to RS.cheer (RSCheer).
var cheer_plays: int:
	get: return RS.cheer.cheer_plays
	set(v): RS.cheer.cheer_plays = v
var cheer_dropped: int:
	get: return RS.cheer.cheer_dropped
	set(v): RS.cheer.cheer_dropped = v
var cheer_seconds_override: float:
	get: return RS.cheer.cheer_seconds_override
	set(v): RS.cheer.cheer_seconds_override = v

## Forwarded to RS.slots (RSSlots).
var slots_runs: int:
	get: return RS.slots.slots_runs
	set(v): RS.slots.slots_runs = v
var slots_dropped: int:
	get: return RS.slots.slots_dropped
	set(v): RS.slots.slots_dropped = v
var slots_duplicates: int:
	get: return RS.slots.slots_duplicates
	set(v): RS.slots.slots_duplicates = v
var slots_stale: int:
	get: return RS.slots.slots_stale
	set(v): RS.slots.slots_stale = v
var slots_invalid: int:
	get: return RS.slots.slots_invalid
	set(v): RS.slots.slots_invalid = v
var slots_suppressed: int:
	get: return RS.slots.slots_suppressed
	set(v): RS.slots.slots_suppressed = v
var slots_spin_sfx_plays: int:
	get: return RS.slots.slots_spin_sfx_plays
	set(v): RS.slots.slots_spin_sfx_plays = v
var slots_win_sfx_plays: int:
	get: return RS.slots.slots_win_sfx_plays
	set(v): RS.slots.slots_win_sfx_plays = v
var slots_seconds_scale: float:
	get: return RS.slots.slots_seconds_scale
	set(v): RS.slots.slots_seconds_scale = v
var _slots_seen: Dictionary:
	get: return RS.slots._slots_seen
	set(v): RS.slots._slots_seen = v

## Effect tables (see RSEffects), built by _build_effects() in start().
## Generic channel-point rewards: no channel names, OBS sources, local programs
## or channel-specific assets. Always on (GATE_NONE), except "beans",
## "Granades!" and "fart" (Interactions Effects toggles GATE_BEANS /
## GATE_GRENADES / GATE_FART, default on).
var reward_effects: RSEffects
## The Cheer! reward. Its title is a setting (cheer_reward_title()), so it is a
## single entry matched after reward_effects rather than a table key. Gate
## GATE_CHEER (default on).
var _cheer_effect: RSEffects.Entry
## Kevin's channel-specific channel-point rewards (OBS sources, named streamers,
## Windows paths, local_res assets). Gate KEVIN; matched after Cheer!.
var kevin_reward_effects: RSEffects
## Custom Power-ups by title (relay only). Each mapped title has its own gate
## (default off): GATE_MULLION_BEANZ_POWER_UP, GATE_JUMPSCARE,
## GATE_TURN_STREAM_OFF_POWER_UP. Default gate KEVIN (unmapped titles).
var power_up_effects: RSEffects
## Twitch Extension Bits products by SKU (relay only). The public catalog
## (GENERIC_EXTENSION_SKUS) is generic: default gate NONE and each SKU behind
## its Interactions toggle (GENERIC_EXTENSION_SKU_GATES), so it never needs
## kevin_channel_extras. A channel-specific SKU must be added with gate
## RSEffects.GATE_KEVIN explicitly. Never an SKU for Turn Stream Off (Power-up
## only).
var extension_effects: RSEffects
## Paid relay power-ups and SKUs already handled, keyed "<kind>:<relay_event_id>"
## (kind = power_up / extension, so the two never collide). Checked first in
## on_power_up / on_extension_interaction (_paid_duplicate). Channel-point
## redemptions have their own set (redemption_seen).
## Saved to the paid ledger (RSPaidLedger) as soon as an id is recorded, before
## the effect runs, so a re-delivery after a crash is still a duplicate.
var paid_seen := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)
## Relay cheers already handled, keyed "cheer:<relay_event_id>". Their own set
## (same cap) so a busy cheer stream can't evict power-up / SKU ids from
## paid_seen. Checked first in on_cheered (_paid_duplicate, see _seen_for).
## Saved to the paid ledger like paid_seen.
var cheer_seen := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)
## Relay channel-point redemptions already handled, keyed
## "redemption:<relay_event_id>" (nivek's envelope id, the EventSub message id).
## Checked first in on_channel_points_redeemed (_redemption_duplicate). Own set
## (same cap) so a busy redemption stream can't evict paid ids. Saved to the
## paid ledger ("seen"/"redemption") as soon as an id is recorded, before the
## effect runs, so a re-delivery after a crash (the relay saves its cursor only
## after the event was handled) is still a duplicate. An empty id (the
## direct-Twitch path, which drops repeated message ids itself) is never one.
var redemption_seen := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)
## Relay follows already alerted, keyed "follow:<relay_event_id>" (the
## envelope id is the EventSub message id). Checked first in on_followed
## (_follow_refused). Own set (same cap) so a follow-bot wave can't evict
## paid or redemption ids. Saved to the paid ledger ("seen"/"follow") as
## soon as an id is recorded, like redemption_seen. An empty id (the
## direct-Twitch path) is never a duplicate.
var follow_seen := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)
## Where the paid ledger lives (RSPaidLedger: seen ids + waiting paid scares).
## Vars so the smoke test can point a fresh RSCustom at temp paths.
var paid_ledger_path: String = RSPaidLedger.PATH
var paid_ledger_tmp_path: String = RSPaidLedger.TMP_PATH
## True once start() loaded the ledger: only then is it written, so nothing
## overwrites a saved ledger before it was read.
var _paid_ledger_loaded: bool = false
## Ledger writes (read by the smoke test).
var paid_ledger_saves: int = 0
## True when the ledger file was unreadable at load and could not be moved
## aside (RSPaidLedger.read_file "save_blocked"): nothing is written for the
## rest of the session, so the saved ids in it are never replaced by the
## near-empty in-memory set. Dedupe still works in memory.
var _paid_ledger_save_blocked: bool = false
## Ledger writes skipped because of _paid_ledger_save_blocked (smoke test).
var paid_ledger_saves_blocked: int = 0
## Waiting paid triggers put back into their queue from the ledger at start,
## and saved ones that could not be (unknown table / key, not a queued paid
## entry; logged).
var paid_restored: int = 0
var paid_restore_skipped: int = 0
## Paid relay events skipped as duplicates (same kind + id seen before):
## power-ups, SKUs and cheers alike.
var paid_duplicates: int = 0
## Relay channel-point redemptions skipped as duplicates (id in redemption_seen).
var redemption_duplicates: int = 0
## Relay channel-point redemptions that ran no effect because they were
## replayed or stale (redemption_stale_reason).
var redemptions_skipped: int = 0
## Relay follows not alerted again because their id was in follow_seen
## (_follow_refused).
var follow_duplicates: int = 0
## Relay follows not alerted because they were replayed or stale
## (follow_stale_reason).
var follow_skipped: int = 0
## Follows (either source) that passed _follow_refused and went on to their
## alert (read by the smoke test).
var follow_alerted: int = 0
## Sub and raid alerts shown (on_subscribed / on_raided; read by the smoke test).
var sub_alerted: int = 0
var raid_alerted: int = 0
## Paid relay events that did not play (RSEffects.run not accepted; paid
## entries are never dropped or cooled down today) and whose id was forgotten
## again (_paid_run).
var paid_released: int = 0
## The one queue both paid jumpscare entries run through (no age skip: paid).
## Counters: jumpscare_queue.runs / .dropped / .timeouts (watchdog, default
## RSEffects.QUEUE_WATCHDOG_S against a ~1.05 s scare).
var jumpscare_queue := RSEffects.Queue.new("jumpscare", JUMPSCARE_QUEUE_CAP, JUMPSCARE_GAP_S)
## Tests only: > 0 shows each jumpscare for this many seconds instead of
## JUMPSCARE_WOMAN_SECONDS.
var jumpscare_seconds_override: float = 0.0
## Bumped by abort_jumpscare(). jumpscare_woman() records it at the start and,
## after each await, does nothing more if it changed: an aborted scare's
## coroutine never re-shows the face or hides / silences a newer scare.
var _jumpscare_gen: int = 0
## Scares hidden by abort_jumpscare() (the queue's watchdog gave up on them).
var jumpscare_aborts: int = 0
## Turn Stream Off countdowns started (Power-up), and triggers
## refused as replayed / stale / untimestamped (read by the smoke test).
var turn_stream_off_started: int = 0
var turn_stream_off_refused: int = 0
## Turn Stream Off triggers ignored because their toggle is off (read by the
## smoke test).
var turn_stream_off_ignored: int = 0
## Turn Stream Off triggers ignored because a countdown bar was already up
## (one countdown, one StopStream; read by the smoke test).
var turn_stream_off_overlapping: int = 0
## The countdown bar of the running Turn Stream Off (null / freed when none).
var _turn_stream_off_bar: Node = null


func start():
	_log.i("Started")
	_build_effects()
	_build_relay_commands()
	RS.twitcher.received_chat_message.connect(on_chat)
	# Channel-point redemptions, like cheers: the nivek relay when configured,
	# else direct from Twitch (RS.rebind_redemption_source re-points it).
	RS.redemption_source().channel_points_redeemed.connect(on_channel_points_redeemed)
	# Follows: RSMain's router passes each one on from the source that owns
	# follows (RS.follow_source(): the relay once nivek confirmed
	# channel.follow, else Twitcher), so each follow arrives once.
	RS.followed.connect(on_followed)
	# Subs and raids: RSMain's router passes each one on once from the source
	# that owns the kind (RS.sub_raid_source(): the relay once nivek confirmed
	# its EventSub type, else Twitcher). Gift batches (RS.sub_gifted) and resubs
	# (RS.resubscribed) show no alert, as before: a gifted sub's alert comes
	# from each recipient's subscribe event.
	RS.raided.connect(on_raided)
	RS.subscribed.connect(on_subscribed)
	# Cheers come from the nivek relay when configured, else direct from Twitch.
	RS.cheer_source().cheered.connect(on_cheered)
	# Custom Power-ups exist only on the relay -- twitcher has no equivalent event.
	if RS.nivek_relay:
		RS.nivek_relay.power_up_redeemed.connect(on_power_up)
		# Twitch Extension Bits interactions -- relay-only, like power-ups.
		RS.nivek_relay.extension_interaction.connect(on_extension_interaction)
		# Slot machine spins: connected by RSSlots.start() (RS.slots).
		# Chat commands -- relay-only: nivek reads chat (see add_commands).
		RS.nivek_relay.command_received.connect(on_relay_command)
	RS.twitcher.connected_to_twitch.connect(add_commands)
	RS.twitcher.first_session_message.connect(on_first_session_message)
	# Warm the jumpscare assets + audio device off the hot path (unawaited).
	_prime_jumpscare()
	# Paid ids already handled and scares still waiting at the last quit/crash.
	# Before any relay event: the relay connects only after this returns.
	_load_paid_ledger()
	# The cheer sprites + applause and the slots sounds are loaded by
	# RSCheer.start() / RSSlots.start(), called right after this.


# Reads the paid ledger (RSPaidLedger) into paid_seen / cheer_seen, starts
# saving it whenever jumpscare_queue changes, then puts the saved waiting paid
# triggers back into their queue in their old order (relay_replay = true). They
# play even if their toggle was turned off since: the purchase was accepted
# while it was on. A saved trigger whose entry no longer exists (or is no longer
# a queued paid entry) is logged and left out; the next save drops it. An
# unreadable or corrupt ledger file is renamed to paid_effects.json.bad (a free
# name) by RSPaidLedger.read_file before the save below writes a new one; if it
# could not be renamed, no save happens this session (_paid_ledger_save_blocked).
func _load_paid_ledger() -> void:
	var ledger: Dictionary = RSPaidLedger.read_file(paid_ledger_path, paid_ledger_tmp_path)
	paid_seen.restore(ledger["seen"]["paid"])
	cheer_seen.restore(ledger["seen"]["cheer"])
	redemption_seen.restore(ledger["seen"]["redemption"])
	follow_seen.restore(ledger["seen"]["follow"])
	_paid_ledger_save_blocked = ledger.get("save_blocked", false) == true
	if _paid_ledger_save_blocked:
		var blocked_msg := "Paid ledger %s could not be moved aside: it is not written this session, so its saved ids are kept" % paid_ledger_path
		_log.w(blocked_msg)
		push_warning("RSCustom: " + blocked_msg)
	if not jumpscare_queue.waiting_changed.is_connected(_save_paid_ledger):
		jumpscare_queue.waiting_changed.connect(_save_paid_ledger)
	var pending: Array = ledger["pending"]
	for item: Dictionary in pending:
		var table: RSEffects = null
		match str(item["table"]):
			"power_up": table = power_up_effects
			"extension": table = extension_effects
		var key := str(item["key"])
		var data := RSTwitchEventData.from_persist_dict(item["event"])
		var e: RSEffects.Entry = table.find(key) if table != null else null
		if e == null or not e.paid or e.queue == null:
			paid_restore_skipped += 1
			var msg := "Saved paid trigger %s '%s' from %s can't be restored (no queued paid entry), skipped" % [
				item["table"], key, RSEffects.describe(null, data)]
			_log.w(msg)
			push_warning("RSCustom: " + msg)
			continue
		paid_restored += 1
		_log.i("Restoring saved paid trigger %s '%s' from %s" % [item["table"], key, RSEffects.describe(null, data)])
		RSEffects.run(e, null, data)
	# Saving is off until here, so a partly restored queue is never written (the
	# first restored scare may already be running: it is left out). Then write
	# the file back without what started or was skipped above.
	_paid_ledger_loaded = true
	_save_paid_ledger()


# Writes the paid ledger: paid_seen, cheer_seen, redemption_seen, follow_seen and the paid triggers in
# jumpscare_queue that haven't started (RSEffects.Queue.pending_snapshot).
# Called right after a new paid id is recorded (before its effect runs), after
# one is released, and on every jumpscare_queue change. Nothing before
# _load_paid_ledger.
func _save_paid_ledger() -> void:
	if not _paid_ledger_loaded:
		return
	if _paid_ledger_save_blocked:
		paid_ledger_saves_blocked += 1
		return
	var pending: Array = []
	for p: RSEffects.Pending in jumpscare_queue.pending_snapshot():
		if p.entry.paid and not p.entry.table.is_empty() and p.data != null:
			pending.append({"table": p.entry.table, "key": p.entry.key, "event": p.data.to_persist_dict()})
	var ledger := {
		"version": RSPaidLedger.VERSION,
		"seen": {"paid": paid_seen.ids(), "cheer": cheer_seen.ids(), "redemption": redemption_seen.ids(),
			"follow": follow_seen.ids()},
		"pending": pending,
	}
	paid_ledger_saves += 1
	RSPaidLedger.write_file(paid_ledger_path, paid_ledger_tmp_path, ledger)

# Trigger key -> effect tables. Lambdas resolve RS.physic_scene, RS.alert_scene,
# etc. when they run, not here. Vetted entries are plain (data) methods: the
# vetting UI stores the callable and calls it with (data) later (wrapped in
# _credit_redemption_first: thanks banner once accepted). Every other
# entry is called with (user, data); user is null for power-ups and SKUs.
# New channel-specific triggers go in kevin_reward_effects or behind
# RSEffects.GATE_KEVIN.
func _build_effects() -> void:
	var r := RSEffects.new(RSEffects.GATE_NONE)
	# beans, Granades! and fart are behind their Interactions "Effects" toggles
	# (default on); the other generic rewards are always on.
	r.add("beans", func(_u, d): beans(d.username), false, GATE_BEANS)
	r.add("Give advice", _credit_redemption_first(give_advice), true)
	r.add("Get advice", func(_u, d): get_advice(d))
	r.add("Force raid a random streamer", func(u, d): RS.alert_scene.wheel_of_random_raid(u, d.user_input))
	r.add("Change Stream Title", _credit_redemption_first(change_stream_title), true)
	r.add("Granades!", func(_u, _d): RS.physic_scene.spawn_grenade(), false, GATE_GRENADES)
	r.add("fart", func(_u, _d): play_fart(), false, GATE_FART)
	# Ungated. Awaited by its own queue (one run at a time): returns once drained.
	r.add(RSHydration.REWARD_TITLE, func(_u, _d): await hydration_check())
	r.use_queue(RSHydration.REWARD_TITLE, RS.hydration.queue)
	r.set_abort(RSHydration.REWARD_TITLE, RS.hydration.stop_now)
	reward_effects = r

	# Behind the "Cheer" Effects toggle (default on).
	_cheer_effect = RSEffects.Entry.new(CHEER_REWARD_TITLE, func(_u, _d): cheer(), GATE_CHEER)

	var k := RSEffects.new(RSEffects.GATE_KEVIN)
	k.add("open useless website", func(_u, _d): open_useless_website())
	k.add("open browser history", func(_u, _d): open_browser_history())
	k.add("remove the cig break overlay", func(_u, _d): toggle_cig_overlay())
	k.add("Raid kani_dev", func(u, d): raid_kani(u, d))
	k.add("Impersonate iRadDev", _credit_redemption_first(impersonate_iRad), true)
	k.add("Do it!", func(_u, _d): play_doit())
	k.add("Toggle mute mic on stream", func(u, _d): _toggle_mic_mute(u))
	k.add("Change streamer colour", func(_u, d): change_streamer_colour(d.user_input))
	k.add("Beer Nye!", func(_u, _d): beer_nye_the_science_guy())
	k.add("smoke chirp", func(_u, _d): play_smoke_chirp_sound())
	kevin_reward_effects = k

	# Power-ups and SKUs are paid (true): they may queue, never age-skip.
	# The table's default gate stays KEVIN, so an unmapped title is ignored while
	# the extras are off; every mapped Power-up has its own toggle (default off).
	var p := RSEffects.new(RSEffects.GATE_KEVIN, true, "power_up")
	# Same behavior as the "!b 69" chat command, 11 times over. Own toggle
	# (mullion_beanz_power_up_enabled), not kevin_channel_extras.
	# Paid entries are added with _add_paid: label = the banner's "<name> unleashed
	# <label>!", credited when the effect starts (see _thanks_first).
	_add_paid(p, RSThanks.KIND_POWER_UP, MULLION_BEANZ_POWER_UP, "mullion beanz", func(_u, _d): _mullion_beanz(), GATE_MULLION_BEANZ_POWER_UP)
	# Awaited by jumpscare_queue: returns once the scare is hidden. Toggle
	# jumpscare_enabled, shared with the jumpscare_woman SKU below.
	_add_paid(p, RSThanks.KIND_POWER_UP, JUMPSCARE_POWER_UP, "a jumpscare", func(_u, _d): await jumpscare_woman(), GATE_JUMPSCARE)
	p.use_queue(JUMPSCARE_POWER_UP, jumpscare_queue)
	# Watchdog only: a scare abandoned while showing is hidden so the next one plays.
	p.set_abort(JUMPSCARE_POWER_UP, abort_jumpscare)
	# Turn Stream Off: own gate (default off), not kevin_channel_extras. Fresh
	# live events only: on_power_up checks turn_stream_off_stale_reason before
	# running it.
	_add_paid(p, RSThanks.KIND_POWER_UP, TURN_STREAM_OFF_POWER_UP, TURN_STREAM_OFF_POWER_UP, func(_u, d): turn_stream_off(d), GATE_TURN_STREAM_OFF_POWER_UP)
	power_up_effects = p

	# Twitch Extension Bits products: the public catalog (GENERIC_EXTENSION_SKUS),
	# generic, so the table's default gate is NONE and nothing in it needs
	# kevin_channel_extras; each SKU is behind its Interactions toggle
	# (GENERIC_EXTENSION_SKU_GATES). Unknown SKUs are logged as unmapped. A
	# channel-specific product would be added with gate RSEffects.GATE_KEVIN.
	# No Turn Stream Off SKU, on purpose (Power-up only). Labels and the suggested
	# Bits come from GENERIC_EXTENSION_SKUS.
	var x := RSEffects.new(RSEffects.GATE_NONE, true, "extension")
	var beans_fn := func(_u, _d): spawn_fake_beans("", null, PackedStringArray([str(EXTENSION_BEANS)]))
	# 69 fake beans (same as the "!b 69" chat command). test_beans is the
	# existing in-development console product. Toggle beans_effect_enabled.
	_add_paid(x, RSThanks.KIND_EXTENSION, "beans", _sku_label("beans"), beans_fn, GENERIC_EXTENSION_SKU_GATES["beans"])
	_add_paid(x, RSThanks.KIND_EXTENSION, "test_beans", _sku_label("test_beans"), beans_fn, GENERIC_EXTENSION_SKU_GATES["test_beans"])
	# A handful of grenades (spawn_grenade; the physics scene caps live grenades).
	# Toggle grenades_effect_enabled.
	_add_paid(x, RSThanks.KIND_EXTENSION, "grenades", _sku_label("grenades"),
		func(_u, _d): spawn_grenade("", null, PackedStringArray([str(EXTENSION_GRENADES)])),
		GENERIC_EXTENSION_SKU_GATES["grenades"])
	# A centered scary image + a scream (see jumpscare_woman). Same queue as the
	# jumpscare power-up, so paid scares never overlap or get swallowed, and the
	# same toggle (jumpscare_enabled).
	_add_paid(x, RSThanks.KIND_EXTENSION, "jumpscare_woman", _sku_label("jumpscare_woman"), func(_u, _d): await jumpscare_woman(),
		GENERIC_EXTENSION_SKU_GATES["jumpscare_woman"])
	x.use_queue("jumpscare_woman", jumpscare_queue)
	x.set_abort("jumpscare_woman", abort_jumpscare)
	extension_effects = x


## Every generic chat command: [name, callback, description, aliases]. The
## lowercase name is nivek's canonical `command`. Aliases are for !help only
## (nivek resolves them). Kevin's own are in _kevin_command_specs.
func _command_specs() -> Array:
	return [
		["add_me", RS.user_mng._on_user_request_add, "Adds you to the known users of the Ridiculous Stream.", []],
		["discord", discord, "Get an invite to the best discord server ever, with so many channels!", []],
		["knock", knock, "knock", []],
		["whostream", whostream, "Shows who, in the known users, is streaming at the moment.", []],
		["d", play_discord_notification, "Plays a discord notification.", []],
		["quack", RS.play_sfx.bind("quack"), "Quack!", []],
		["beginning", play_beginning, "Plays \"In the beginning\".", []],
		["yippee", play_yippee, "Plays \"Yippee!\".", []],
		# !fart and !b are behind their Effects toggles (fart / beans), checked at
		# call time (_effect_refused).
		["fart", chat_fart, "Plays a random fart sound", []],
		["twist_it", play_twist_it, "Plays twist it sound effect", []],
		["b", chat_beans, "Those beans are fake!", []],
		["n", add_name_to_scene, "Add your smol name to the stream.", []],
		["shake", shake_bodies, "These beans on stream need shaking!", []],
		["snow", let_it_snow, "Manadono has snow on stream, we have our snow at home!" if kevin_extras_on() else "Let it snow on stream!", []],
		["laser", laser, "Laseeeeeeerrsss!", []],
		["nuke", nuke, "Too many beans, too many...", []],
		["zeroG", zero_g, "Beans in space!", ["zerog", "0g", "0G"]],
		["g", spawn_grenade, "Spawn grenades on stream", ["grenade", "granade", "grandma", "grenades"]],
	]


## Kevin's channel-specific chat commands, same shape as _command_specs.
## Names must match KEVIN_CHAT_COMMANDS.
func _kevin_command_specs() -> Array:
	return [
		["c_source", c_source, "Get a link to Finisfine voice acting master class.", []],
		["pandano", pandano, "Complain about pandacoder with our truly Jern!", []],
		["toggle_music", toggle_music, "Vex667 can toggle the music on stream. You too!", []],
		["mika", play_mika_system_of_a_down, "System of a down is like... by Mika_Shiyu", []],
		["scawy", play_scawy_dunkaccino, "What's my name? Scawy Pastry!", []],
		["irad", play_irad_being_irad, "How it is to be like the streamer?", []],
	]


## Fills relay_commands (canonical name -> handler) from the specs. Kevin's are
## always in it: each refuses at call time while the extras are off.
func _build_relay_commands() -> void:
	relay_commands.clear()
	for spec: Array in _command_specs() + _kevin_command_specs():
		relay_commands[(spec[0] as String).to_lower()] = spec[1]


## A chat command from nivek (RSNivekRelay.command_received; `cmd` is
## RSNivekRelay.command_parse's Dictionary): runs the handler with the chatter
## and arguments it used to get from Twitcher. The handlers parse and clamp the
## arguments and check their own toggles. A command this overlay doesn't know
## (newer nivek) is ignored.
func on_relay_command(cmd: Dictionary) -> void:
	var command: String = cmd["command"]
	if not relay_commands.has(command):
		relay_commands_unknown += 1
		_log.d("unknown chat command from nivek ignored: %s" % command.left(40).c_escape())
		return
	var blocked: String = _relay_command_blocked(cmd)
	if not blocked.is_empty():
		_log.i("!%s ignored: %s" % [command, blocked])
		return
	var login: String = cmd["user_login"]
	var args: PackedStringArray = cmd["args"]
	var args_typed: Array[String] = []
	args_typed.assign(Array(args))
	var msg := TwitchChatMessage.new()
	msg.chatter_user_id = cmd["user_id"]
	msg.chatter_user_login = login
	msg.chatter_user_name = cmd["user_name"]
	msg.color = cmd["user_color"]
	msg.message = TwitchChatMessage.Message.new()
	msg.message.text = " ".join(PackedStringArray(["!" + command]) + args)
	var info := TwitchCommandInfo.new(null, RS.settings.broadcaster_name, login, args_typed, msg)
	(relay_commands[command] as Callable).call(login, info, args)


## Why a known relay command can't run ("" = it can): it needs to know the
## chatter and the frame doesn't say, or it needs the Twitch API while Twitch is
## not connected (e.g. only a device token), where the add-on would wait forever
## for a sign-in.
func _relay_command_blocked(cmd: Dictionary) -> String:
	var login: String = cmd["user_login"]
	var connected: bool = RS.twitcher.is_connected_to_twitch
	match cmd["command"]:
		"n":
			if login.is_empty(): return "no viewer name"
			if not connected and not RS.user_mng.is_username_known(login): return "Twitch is not connected"
		"add_me":
			if not (cmd["user_id"] as String).is_valid_int(): return "no viewer id"
			if not connected: return "Twitch is not connected"
		"whostream":
			if not connected: return "Twitch is not connected"
	return ""


## Lists the chat commands with Twitcher once it is connected, for !help and the
## summary's command counts (RSSummaryMng._is_command) only. They run nothing
## from there: nivek reads chat and sends each command over the relay
## (on_relay_command), so acting on the local chat message too would run it
## twice.
func add_commands() -> void:
	if not _commands_added:
		for spec: Array in _command_specs():
			_list_command(spec)
		_commands_added = true
		_log.i("Chat commands listed for !help.")
	sync_kevin_commands()


## Lists Kevin's chat commands (see add_commands) while kevin_channel_extras is
## on and removes them while it is off. Does nothing before add_commands ran (no
## Twitch connection yet). Called from add_commands and when the config window's
## "Kevin channel extras" checkbox changes, so no reconnect is needed.
func sync_kevin_commands() -> void:
	if not _commands_added:
		return
	if kevin_extras_on():
		if not _kevin_commands.is_empty():
			return
		for spec: Array in _kevin_command_specs():
			var cmd: TwitchCommand = _list_command(spec)
			if cmd != null:
				_kevin_commands.append(cmd)
		_log.i("Kevin channel extras: %d chat commands listed." % _kevin_commands.size())
	elif not _kevin_commands.is_empty():
		for cmd in _kevin_commands:
			if is_instance_valid(cmd):
				cmd.queue_free()
		_kevin_commands.clear()
		_log.i("Kevin channel extras off: channel-specific chat commands removed.")


## Names of Kevin's chat commands listed right now (smoke test).
func kevin_command_names() -> PackedStringArray:
	var out := PackedStringArray()
	for cmd in _kevin_commands:
		if is_instance_valid(cmd) and not cmd.is_queued_for_deletion():
			out.append(cmd.command)
	return out


## "!b [n]": spawn_fake_beans unless the Beans toggle (beans_effect_enabled) is
## off. Kevin's named presets ("!b vex") also need kevin_channel_extras
## (spawn_fake_beans checks that).
func chat_beans(
			from_username: String = "",
			info: TwitchCommandInfo = null,
			args: PackedStringArray = []
		) -> void:
	if _effect_refused(GATE_BEANS, "!b"): return
	spawn_fake_beans(from_username, info, args)


## "!fart": play_fart unless the Fart toggle (fart_effect_enabled) is off.
func chat_fart(
			from_username: String = "",
			info: TwitchCommandInfo = null,
			args: PackedStringArray = []
		) -> void:
	if _effect_refused(GATE_FART, "!fart"): return
	play_fart(from_username, info, args)


## True (logged, counted in effect_toggle_refused) when a chat command must not
## run because its Interactions toggle (`gate`, a bool on RS.settings) is off.
func _effect_refused(gate: StringName, what: String) -> bool:
	if RS.settings != null and RSEffects.gate_open(gate):
		return false
	effect_toggle_refused += 1
	_log.i("%s ignored: %s is off" % [what, gate])
	return true


## True while kevin_channel_extras is on (RSEffects.GATE_KEVIN open).
static func kevin_extras_on() -> bool:
	return RS.settings != null and RSEffects.gate_open(RSEffects.GATE_KEVIN)


## True (and logged, counted) when a Kevin-only command or OBS action must not
## run because kevin_channel_extras is off.
func _kevin_refused(what: String) -> bool:
	if kevin_extras_on():
		return false
	kevin_extras_refused += 1
	_log.i("%s ignored: kevin_channel_extras is off" % what)
	return true


## A chat line from the overlay (chat_hook in tests, else Twitch chat). Dropped
## while Twitch is not connected: the add-on would wait for a sign-in and post it
## much later.
func _chat(msg: String) -> void:
	if chat_hook.is_valid():
		chat_hook.call(msg)
	elif RS.twitcher.is_connected_to_twitch:
		RS.twitcher.chat(msg)
	else:
		_log.i("chat line not posted: Twitch is not connected")


## The configured OBS name for `key` (an RSSettings.OBS_NAME_DEFAULTS
## property, e.g. &"obs_overlay_scene").
static func _obs_name(key: StringName) -> String:
	return NoOBSWS.obs_name(key)


## Test seam for the OBS actions on Kevin's OBS names: true when obs_hook
## took the call (the caller returns), false to talk to OBS as before.
func _obs_hooked(action: String, args: Array = []) -> bool:
	if not obs_hook.is_valid():
		return false
	obs_hook.call(action, args)
	return true


func _list_command(spec: Array) -> TwitchCommand:
	var cmd: TwitchCommand = RS.twitcher.add_command(spec[0], _on_local_command)
	if cmd == null:
		return null
	cmd.description = spec[2]
	for alias: String in spec[3]:
		cmd.add_alias(alias)
	return cmd


## A listed command typed in the chat Twitcher reads: does nothing on purpose
## (see add_commands).
func _on_local_command(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	pass


func on_chat(t_message: TwitchChatMessage) -> void:
	var message: String = t_message.message.text
	var user_id: int = int(t_message.chatter_user_id)
	var user: RSUser = await RS.user_mng.get_any_user_from_user_id(user_id)
	if not message.begins_with("!"):
		add_notification_scene(user)
	# Kevin's channel-specific text triggers. Off unless kevin_channel_extras is set.
	if not RS.settings.kevin_channel_extras: return
	if "kiwi" in message.to_lower(): OS.shell_open("https://cdn.discordapp.com/attachments/1221896398706835527/1296143099478933566/IMG_2351.jpg?ex=671136d4&is=670fe554&hm=a909489ef95bd303ec49c2c559d869fc1da209e9ae3eb9a25ed085e055cdb183&")
	if t_message.chatter_user_name == "theyagich" and message == "wb!": yag_welcome_back()
	if "dawdle" in message: destructibles_names("dawdle")


func chat_on_stream_off(username: String) -> void:
	var message := "%s thank you for trying. The stream is off, but yeah, the plugin is still on..."%username
	RS.twitcher.chat(message)


func on_first_session_message(t_message: TwitchChatMessage) -> void:
	# Depends on Kevin's OBS setup (stream-on state via no-OBS-ws), so it's part of
	# kevin_channel_extras. Without OBS it returned here anyway.
	if not RS.settings.kevin_channel_extras: return
	if !RS.no_obs_ws.is_stream_on: return
	var user_id: int = int(t_message.chatter_user_id)
	var user: RSUser = await RS.user_mng.get_any_user_from_user_id(user_id)
	if RS.user_mng.is_user_id_known(user_id):
		user.twitch_chat_color = await RS.twitcher.get_user_color(user.user_id)
		# TODO: move this to user manager
		RS.user_mng.save_user(user)
	destructibles_names(t_message.chatter_user_name)
	if user.auto_shoutout:
		RS.shoutout_mng.add_shoutout(user)
	# let the physic name appear in the editor


func on_channel_points_redeemed(data: RSTwitchEventData) -> void:
	# Relay redemptions only (the direct-Twitch path has no id and no replay):
	# a repeated envelope id (nivek re-sending it, or re-delivering it after a
	# crash) runs nothing, then a replayed or stale one runs nothing. Both
	# return before any await. RSSummaryMng counts on its own (a replayed one
	# is still counted, once), and the relay advances its cursor either way.
	if _redemption_duplicate(data):
		_log.i("Reward '%s' from %s: duplicate id %s (seq %d), skipped" % [data.reward_title, data.username, data.relay_event_id, data.relay_seq])
		return
	var stale := redemption_stale_reason(data)
	if not stale.is_empty():
		redemptions_skipped += 1
		_log.i("Reward '%s' from %s %s (seq %d): no effect run" % [data.reward_title, data.username, stale, data.relay_seq])
		return
	_log.i("Channel points redeemed. %s -> %s" % [data.username, data.reward_title] )
	var user: RSUser = await RS.user_mng.get_any_user_from_username(data.username)
	#if await !RS.no_obs_ws.is_stream_on: chat_on_stream_off(data.username); return
	# Precedence: generic literal titles, then the Cheer! title (a setting), then
	# Kevin's titles (only with kevin_channel_extras, read after the await),
	# then the streamer's own custom media named exactly like the reward (M5,
	# RSCustomMediaPlayer.play_reward; generic, ungated, not paid). Other titles
	# do nothing.
	var title: String = data.reward_title
	var e: RSEffects.Entry = reward_effects.find(title)
	if e == null and title == cheer_reward_title():
		e = _cheer_effect
	# Generic entries are open (GATE_NONE) except beans / Granades! / fart and
	# Cheer!, behind their Interactions "Effects" toggles; a closed one does
	# nothing (and the title is not looked up further).
	if e != null and not RSEffects.gate_open(e.gate):
		_log.i("Reward '%s' ignored: %s is off" % [title, e.gate])
		return
	if e == null and RSEffects.gate_open(kevin_reward_effects.gate_for(title)):
		e = kevin_reward_effects.find(title)
	# Viewer credit only for a reward that did something here. A vetted one is
	# credited when it is accepted (_credit_redemption_first), not now.
	var played := false
	if e != null:
		played = RSEffects.accepted(RSEffects.run(e, user, data)) and not e.vetted
	elif is_instance_valid(RS.custom_media_player):
		played = RS.custom_media_player.play_reward(title)
	if played:
		_credit_redemption(data)


func _toggle_mic_mute(user: RSUser) -> void:
	# Kevin's OBS mic input (RSSettings.obs_mic_input, used by NoOBSWS).
	if _kevin_refused("Toggle mute mic on stream"): return
	if user != null and user.username == "trickylady":
		var messages: Array[String] = [
			"C'mon Tricky!",
			"Seems out Tricky has nothing to do in her life. Nothing at all.",
		]
		_chat(messages.pick_random() )
	if _obs_hooked("toggle_mic_mute"): return
	RS.no_obs_ws.toggle_mic_mute()


func on_followed(data: RSTwitchEventData):
	if _follow_refused(data):
		return
	# Follow-alert chain trace (username only); RSEventAlerts.show_event_alert logs the alert steps.
	_log.i("on_followed: user=%s" % data.username)
	show_event_alert(&"follow", "%s just followed!" % _event_name(data.display_name, data.username), EVENT_ALERT_COLOR_FOLLOW)
	_log.i("on_followed: destructibles_names(%s) called (names_on_screen_enabled=%s)" % [data.username, RS.settings.names_on_screen_enabled])
	destructibles_names(data.username)
func on_raided(data: RSTwitchEventData):
	raid_alerted += 1
	var raider_username = data.from_broadcaster_username
	var raider := _event_name(data.from_broadcaster_display_name, raider_username)
	var viewers_txt := "1 viewer" if data.viewers == 1 else "%d viewers" % data.viewers
	show_event_alert(&"raid", "%s is raiding with %s!" % [raider, viewers_txt], EVENT_ALERT_COLOR_RAID)
	destructibles_names(raider_username, data.viewers)
func on_subscribed(data: RSTwitchEventData):
	sub_alerted += 1
	var who := _event_name(data.display_name, data.username)
	var tier: int = maxi(data.tier / 1000, 1) # EventSub sends "1000"/"2000"/"3000"
	var text: String = "%s got a gifted Tier %d sub!" % [who, tier] if data.is_gift \
		else "%s subscribed at Tier %d!" % [who, tier]
	show_event_alert(&"sub", text, EVENT_ALERT_COLOR_SUB)
func on_cheered(data: RSTwitchEventData):
	var who := data.display_name if not data.display_name.is_empty() else data.username
	# Relay cheers carry the EventSub message id; the direct-Twitch path has none
	# (never a duplicate here, twitcher drops repeated message ids itself).
	if _paid_duplicate("cheer", data):
		_log.i("Cheer: %d bits from %s: duplicate id %s (seq %d), skipped" % [data.bits, who, data.relay_event_id, data.relay_seq])
		return
	_log.i("Cheer: %d bits from %s (anon=%s)" % [data.bits, who, data.is_anonymous])
	# Viewer credit, after the dedupe so a duplicate id gets no second banner.
	_credit_thanks(RSThanks.KIND_CHEER, RSThanks.ANONYMOUS if data.is_anonymous else who, "", data.bits)
	# Starter reaction so a cheer visibly does something on the overlay. Spawns the
	# cheerer's name as physics text, roughly scaled by bits. TODO(kevin): art-direct
	# this into the real cheer alert (dedicated scene/animation/sfx).
	if data.is_anonymous or data.username.is_empty():
		return
	var quantity: int = clampi(data.bits / 100, 1, 20)
	destructibles_names(data.username, quantity)

# Custom Power-ups arrive via the nivek relay. Dispatch on the power-up's title
# through power_up_effects. Add an entry per power-up in _build_effects().
func on_power_up(data: RSTwitchEventData):
	# Dedupe first (before the log and the gate, like slots): one line, no run.
	if _paid_duplicate("power_up", data):
		_log.i("Power-up '%s' from %s: duplicate id %s (seq %d), skipped" % [data.power_up_title, data.username, data.relay_event_id, data.relay_seq])
		return
	_log.i("Power-up: '%s' (%d bits) from %s" % [data.power_up_title, data.bits, data.username])
	# Every mapped Power-up has its own toggle (default off), none is a Kevin
	# extra: "A mullion beanz" (mullion_beanz_power_up_enabled), "jumpscare"
	# (jumpscare_enabled, shared with the jumpscare_woman SKU) and "Turn Stream
	# Off" (turn_stream_off_power_up_enabled). The table's default gate is KEVIN,
	# so unmapped titles are ignored while the extras are off.
	var gate: StringName = power_up_effects.gate_for(data.power_up_title)
	if not RSEffects.gate_open(gate):
		_log.i("Power-up '%s' ignored: %s is off" % [data.power_up_title, gate])
		if data.power_up_title == TURN_STREAM_OFF_POWER_UP:
			turn_stream_off_ignored += 1
		return
	var e: RSEffects.Entry = power_up_effects.find(data.power_up_title)
	if e == null:
		_log.i("Unmapped power-up '%s' -- add an entry in RSCustom._build_effects()" % data.power_up_title)
		return
	if data.power_up_title == TURN_STREAM_OFF_POWER_UP and _turn_stream_off_refused(data):
		return
	# Viewer credit comes from the run callable itself (_thanks_first), when it starts.
	_paid_run("power_up", e, data)


# True when this relay channel-point redemption (relay_event_id) was handled
# before; counts it in redemption_duplicates. Otherwise records it in
# redemption_seen and saves the paid ledger at once, before the effect runs
# (same crash reasoning as _paid_duplicate). An empty id is never a duplicate.
func _redemption_duplicate(data: RSTwitchEventData) -> bool:
	if data.relay_event_id.is_empty():
		return false
	if not redemption_seen.check_and_record("redemption:%s" % data.relay_event_id):
		_save_paid_ledger()
		return false
	redemption_duplicates += 1
	return true


# Relay follows, like redemptions (the direct-Twitch path has no id and no
# replay, so it is never refused): a repeated envelope id
# ("follow:<relay_event_id>" in follow_seen, saved to the paid ledger before
# the alert) shows nothing (follow_duplicates), then a replayed or stale one
# shows nothing (follow_skipped). One info line each, username only. The relay
# advances its cursor either way. The relay's pre-ready backlog never gets
# here: RSMain's router drops it (Twitcher owned follows until ready,
# RSMain._route_follow).
func _follow_refused(data: RSTwitchEventData) -> bool:
	if not data.relay_event_id.is_empty():
		if follow_seen.check_and_record("follow:%s" % data.relay_event_id):
			follow_duplicates += 1
			_log.i("Relay follow from %s: duplicate id %s (seq %d), skipped" % [data.username, data.relay_event_id, data.relay_seq])
			return true
		_save_paid_ledger()
	var stale := follow_stale_reason(data)
	if not stale.is_empty():
		follow_skipped += 1
		_log.i("Relay follow from %s %s (seq %d): no alert" % [data.username, stale, data.relay_seq])
		return true
	follow_alerted += 1
	return false


## Why a relay follow must show no alert (and drop no name), or "" to show it.
## Same rule as redemption_stale_reason, with FOLLOW_MAX_AGE_S: replayed
## (reconnect backlog before "ready", or flagged replay/backfill by nivek) is
## refused whatever its age, so a long gap never ends in a wall of old follow
## alerts at Start; live but more than FOLLOW_MAX_AGE_S older than the newest
## relay event of the connection (server times only) is refused. A
## direct-Twitch event, or a live one without a ts, is always "".
static func follow_stale_reason(data: RSTwitchEventData) -> String:
	return _relay_stale_reason(data, FOLLOW_MAX_AGE_S)


## Why a channel-point redemption must run no effect, or "" to run it. Only
## relay events can be refused; a direct-Twitch one (relay_replay false, no
## relay_ts) is always "".
##   - relay_replay (delivered with the reconnect backlog before "ready", i.e.
##     redeemed while the overlay was closed, or flagged replay/backfill by
##     nivek): refused, whatever its age, so a pile of old redemptions (some
##     act on Twitch: Force raid, Change Stream Title) never fires at Start.
##   - Live, but its server ts is more than REDEMPTION_MAX_AGE_S older than the
##     newest relay event seen on the connection (server to server): refused.
## Unlike turn_stream_off_stale_reason, a live event without a ts is kept and
## the local clock is not used (as for live slots spins): a PC clock running
## fast or slow must not drop ordinary live redemptions.
static func redemption_stale_reason(data: RSTwitchEventData) -> String:
	return _relay_stale_reason(data, REDEMPTION_MAX_AGE_S)


## Why a relay sub, gift batch, resub or raid must not be passed on, or "" to
## pass it on. Same rule as follow_stale_reason, with SUB_RAID_MAX_AGE_S. A
## direct-Twitch event is always "". RSMain._route_sub_raid applies it, so a
## Twitcher copy of the same event can still be shown.
static func sub_raid_stale_reason(data: RSTwitchEventData) -> String:
	return _relay_stale_reason(data, SUB_RAID_MAX_AGE_S)


# The shared rule behind redemption_stale_reason, follow_stale_reason and
# sub_raid_stale_reason.
static func _relay_stale_reason(data: RSTwitchEventData, max_age_s: float) -> String:
	if data == null:
		return "has no data"
	if data.relay_replay:
		return "was replayed (reconnect backlog, or flagged replay/backfill)"
	if data.relay_ts >= 0.0 and data.relay_newest_ts >= 0.0 \
			and data.relay_newest_ts - data.relay_ts > max_age_s:
		return "is %.0f s older than the newest relay event" % (data.relay_newest_ts - data.relay_ts)
	return ""


# True when this paid relay event (kind + relay_event_id) was handled before;
# counts it in paid_duplicates. Otherwise records it (in _seen_for(kind)). An
# empty id (direct callers, the direct-Twitch cheer path, older nivek) is never
# a duplicate, so it always runs. A newly recorded id is saved to the paid
# ledger at once, before the effect runs: the relay persists its cursor only
# after the event was handled, so a crash in between re-delivers it, and the
# saved id makes that re-delivery a duplicate instead of a second run.
func _paid_duplicate(kind: String, data: RSTwitchEventData) -> bool:
	if data.relay_event_id.is_empty():
		return false
	if not _seen_for(kind).check_and_record("%s:%s" % [kind, data.relay_event_id]):
		_save_paid_ledger()
		return false
	paid_duplicates += 1
	return true


# The seen-set for a paid kind: cheers have their own (cheer_seen), power-ups
# and SKUs share paid_seen.
func _seen_for(kind: String) -> RSEffects.SeenIds:
	return cheer_seen if kind == "cheer" else paid_seen


# Runs a paid entry. If it was not accepted (paid entries are never dropped by
# a full queue and refuse a cooldown, so that can't happen today) the purchase
# did not play, so its id leaves paid_seen (and the saved ledger): a resend of
# the same event (nivek re-sending it) then plays instead of being skipped as a
# duplicate. Gate-closed and unmapped triggers keep their id: a resend would be
# refused the same way.
func _paid_run(kind: String, e: RSEffects.Entry, data: RSTwitchEventData) -> void:
	var r: RSEffects.RunResult = RSEffects.run(e, null, data)
	if RSEffects.accepted(r) or data.relay_event_id.is_empty():
		return
	_seen_for(kind).forget("%s:%s" % [kind, data.relay_event_id])
	_save_paid_ledger()
	paid_released += 1
	_log.i("Paid %s '%s' not played (%s): id %s released for a resend" % [
		kind, e.key, RSEffects.RunResult.keys()[r], data.relay_event_id])


# The banner label of a catalog SKU (GENERIC_EXTENSION_SKUS), else the SKU.
static func _sku_label(sku: String) -> String:
	var row: Array = GENERIC_EXTENSION_SKUS.get(sku, [])
	return str(row[0]) if not row.is_empty() else sku


# Adds a paid entry whose run callable credits the viewer first (_thanks_first).
# `label` is the entry's display label and the banner's "unleashed <label>".
# `gate` null = the table's default gate.
func _add_paid(t: RSEffects, kind: StringName, key: String, label: String, fn: Callable, gate: Variant = null) -> void:
	t.add(key, _thanks_first(kind, label, fn), false, gate, label)


# Wraps a paid run callable (user, data) so the viewer credit banner (RSThanks)
# is queued when the effect STARTS: when RSEffects.run calls it, or for a queued
# entry (jumpscare_queue) when the queue reaches it. A trigger dropped by a full
# queue, refused by its gate or unmapped never runs, so it gets no banner.
# Awaits `fn`, so the queue still waits for the effect's end and its watchdog
# still applies. Power-ups name the buyer; extension purchases read "A viewer".
func _thanks_first(kind: StringName, label: String, fn: Callable) -> Callable:
	return func(u: RSUser, d: RSTwitchEventData) -> void:
		var who := ""
		if d != null:
			who = d.display_name if not d.display_name.is_empty() else d.username
		_credit_thanks(kind, who, label)
		await fn.call(u, d)


# Viewer credit banner (RSThanks, RS.thanks). Never touches the paid effect: the
# banners have their own queue ("thanks"), independent of jumpscare_queue.
func _credit_thanks(kind: StringName, who: String, label: String, bits: int = 0) -> void:
	if RS.thanks:
		RS.thanks.credit(kind, who, label, bits)


# Viewer credit banner for a channel-point redemption (RSThanks.KIND_REDEMPTION).
func _credit_redemption(data: RSTwitchEventData) -> void:
	var who := data.display_name if not data.display_name.is_empty() else data.username
	_credit_thanks(RSThanks.KIND_REDEMPTION, who, data.reward_title)


# Wraps a vetted reward's callable (data): RSVetting calls it only once the
# redemption is accepted, so a pending or declined one gets no banner.
func _credit_redemption_first(fn: Callable) -> Callable:
	return func(d: RSTwitchEventData) -> void:
		_credit_redemption(d)
		fn.call(d)


# 11 unawaited "!b 69" spawns, so the 11 coroutines interleave.
func _mullion_beanz() -> void:
	for _i: int in 11:
		spawn_fake_beans("", null, PackedStringArray(["69"]))

# Twitch Extension Bits interactions arrive via the nivek relay. Dispatch on the
# product SKU through extension_effects, like on_power_up does for
# power_up_title. Add an entry per Bits product defined in the Twitch developer
# console in _build_effects().
func on_extension_interaction(data: RSTwitchEventData):
	if _paid_duplicate("extension", data):
		_log.i("Extension SKU '%s': duplicate id %s (seq %d), skipped" % [data.product_sku, data.relay_event_id, data.relay_seq])
		return
	_log.i("Extension: sku='%s' (%d bits)" % [data.product_sku, data.bits])
	# Each catalog SKU is behind its Interactions toggle
	# (GENERIC_EXTENSION_SKU_GATES: beans / grenades / jumpscare); a
	# channel-specific SKU added with GATE_KEVIN is refused while that is off.
	var gate: StringName = extension_effects.gate_for(data.product_sku)
	if not RSEffects.gate_open(gate):
		_log.i("Extension SKU '%s' ignored: %s is off" % [data.product_sku, gate])
		return
	var e: RSEffects.Entry = extension_effects.find(data.product_sku)
	if e == null:
		_log.i("Unmapped SKU '%s' -- add an entry in RSCustom._build_effects()" % data.product_sku)
		return
	# Viewer credit comes from the run callable itself (_thanks_first), when it starts.
	_paid_run("extension", e, data)

func add_notification_scene(user: RSUser) -> void:
	if not RS.settings.chat_notifications_enabled: return
	var new_notif_inst = RSGlobals.msg_notif_pack.instantiate()
	RS.add_child(new_notif_inst)
	new_notif_inst.start(user)


#region Event alert forwarders (see RSEventAlerts)
func live_event_alerts() -> Array[Node]:
	return RS.event_alerts.live_event_alerts()


func _event_name(display_name: String, username: String) -> String:
	return RS.event_alerts._event_name(display_name, username)


func show_event_alert(kind: StringName, text: String, color: Color) -> CanvasLayer:
	return RS.event_alerts.show_event_alert(kind, text, color)
#endregion


func parse_tts_command(_info: TwitchCommandInfo = null, args := [], localizazion := "") -> void:
	var text = " ".join(args)
	if localizazion.is_empty():
		localizazion = ["en_GB","en_US","it_IT","es_ES","fr_FR","de_DE","pl_PL","ru_RU"].pick_random()
	tts(text, localizazion)

func play_doit():
	# Kevin's OBS media sources (RSSettings.obs_do_it_media, default
	# do_it_1..3.mp4), one picked at random.
	if _kevin_refused("Do it!"): return
	var media: String = Array(RS.settings.obs_name_list(&"obs_do_it_media")).pick_random()
	if _obs_hooked("restart_media", [media]): return
	RS.no_obs_ws.restart_media(media)


func change_streamer_colour(user_input: String) -> void:
	# Kevin's OBS sources (RSSettings obs_cam_cutout_source /
	# obs_cam_composite_source, default Cam-cutout / Cam-composite) and their
	# obs_colour_filter ("Colour Correction").
	if _kevin_refused("Change streamer colour"): return
	if not user_input.is_valid_html_color():
		_log.w("Change streamer colour didn't work. Colour: %s" % user_input)
		return
	
	var col: Color = Color.html(user_input)
	
	var val: int = (col.b8 << 16) | (col.g8 << 8) | col.r8
	
	var settings_cutout: Dictionary = {
		"color_multiply": val,
	}
	var settings_composite: Dictionary = {
		"opacity": col.a,
	}
	var cutout: String = _obs_name(&"obs_cam_cutout_source")
	var composite: String = _obs_name(&"obs_cam_composite_source")
	var filter: String = _obs_name(&"obs_colour_filter")
	if _obs_hooked("set_item_filter_setting", [cutout, composite, settings_cutout, settings_composite, filter]): return
	RS.no_obs_ws.set_item_filter_setting(cutout, filter, settings_cutout)
	RS.no_obs_ws.set_item_filter_setting(composite, filter, settings_composite)


func impersonate_iRad(data: RSTwitchEventData) -> void:
	var broadcaster_login = data.user_input.split(" ", false, 1)[0]
	broadcaster_login = broadcaster_login.strip_edges()
	broadcaster_login = broadcaster_login.lstrip("@")
	broadcaster_login = broadcaster_login.to_lower()
	var user: RSUser = RS.user_mng.get_known_user_from_username(broadcaster_login)
	var t_user: TwitchUser = user.to_twitch_user()
	var msg = data.user_input.split(" ", false, 1)[1]
	RS.twitcher.chat_message_to_t_user(msg, t_user)


func give_advice(data: RSTwitchEventData) -> void:
	var folder_path := RSSettings.data_dir
	var advice_file = folder_path + "/advice_collection.json"
	var advice_list: Array = []
	check_if_advice_file_exists(advice_file)
	advice_list = RSUtl.load_json(advice_file)
	var new_advice = {
		"adviser": data.display_name,
		"advice": data.user_input,
	}
	advice_list.append(new_advice)
	RSUtl.save_to_json(advice_file, advice_list)

func check_if_advice_file_exists(advice_file: String):
	if not FileAccess.file_exists(advice_file):
		var advice_list = [
				{
					"adviser": "iRadDev",
					"advice": "We don't have enough beans! MORE BEANS!"
				},
				{
					"adviser": "robmblind",
					"advice": "If you want to go fast, go alone. If you want to go far, go together."
				},
			]
		RSUtl.save_to_json(advice_file, advice_list)

func get_advice(data: RSTwitchEventData) -> void:
	var folder_path := RSSettings.data_dir
	var advice_file = folder_path + "/advice_collection.json"
	var advice_list: Array
	check_if_advice_file_exists(advice_file)
	advice_list = RSUtl.load_json(advice_file)
	
	var advice = advice_list.pick_random()
	
	var advice_dic = {
		"user": data.display_name,
		"adviser": advice.adviser,
		"advice": advice.advice,
	}
	var format_string: String = [
		'{user} you know what {adviser} said once? "{advice}"',
		'{user} you should listen to {adviser}: "{advice}"',
		'What {adviser} said to {user} resonated with him/her/they: "{advice}"',
		'{user} was reluctant to learn from {adviser}, but now he enjoys it: "{advice}"',
		'{user} attentively listen to {adviser}: "{advice}"',
		].pick_random()
	
	RS.twitcher.chat(format_string.format(advice_dic) )


func discord(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	var msg: String = discord_reply()
	if msg.is_empty():
		# Blank "Discord invite" in the config window: the command is off.
		_log.i("!discord: no Discord invite URL set, nothing posted.")
		return
	RS.play_sfx("", null, PackedStringArray(), "discord")
	_chat(msg)


## The !discord reply for the saved invite URL (RSSettings.discord_url).
func discord_reply() -> String:
	return discord_reply_for(RS.settings.discord_url if RS.settings else RSSettings.DISCORD_URL_DEFAULT)


## "Join Discord: <url>" with the URL trimmed; "" when the URL is blank (the
## command posts nothing then).
static func discord_reply_for(url: String) -> String:
	var u := url.strip_edges()
	return "" if u.is_empty() else DISCORD_REPLY_PREFIX + u


func c_source(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	if _kevin_refused("!c_source"): return
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("sfx_scissors.ogg")
	$sfx_custom.play()
	var msg = "Check out Trickylady first published game with finisfine special guest: https://trickylady.itch.io/the-exam-scam"
	_chat(msg)

func knock(
		_from_username: String = "",
		_info: TwitchCommandInfo = null,
		_args: PackedStringArray = []
	) -> void:
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("knock.mp3")
	$sfx_custom.play()

func beans(username: String) -> void:
	#if RS.physic_scene.is_closing: return
	var user: RSUser
	if username.is_empty() and !RS.user_mng.known.is_empty():
		user = RS.user_mng.known.values().pick_random()
	elif not username.is_empty():
		user = await RS.user_mng.get_any_user_from_username(username.to_lower())
	
	var beans_param := RSBeansParam.from_json(RSGlobals.PARAMS_CANS)
	if user:
		if user.custom_beans_params:
			beans_param = user.custom_beans_params
	RS.physic_scene.add_image_bodies(beans_param)


func zero_g(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			args: PackedStringArray = [],
		) -> void:
	if not RS.physic_scene:
		RS.twitcher.chat("Wait for the physic scene to be in first!")
		return
	var duration: float = 30.0
	if args.size() > 0:
		if float(args[0]) > 0.0:
			duration = clamp(float(args[0]), 1.0, 180.0)
	
	RS.physic_scene.duration = duration
	RS.physic_scene.zero_g()


func shake_bodies(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	for i: int in 10:
		RS.physic_scene.shake_bodies()
		await get_tree().create_timer(0.05).timeout


func laser(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			args: PackedStringArray = []
		) -> void:
	if RS.physic_scene.is_closing: return
	const ANGLE_DEFAULT = PI/2.85
	var angle: float = float(args[0]) if args.size() >= 1 else ANGLE_DEFAULT
	RS.physic_scene.add_laser(angle)


## The plain fake bean look (cans, a random scale per call), shared by
## spawn_fake_beans and RSGoalUnlock's chaos mode.
static func fake_beans_param() -> RSBeansParam:
	var fake_beans := RSBeansParam.new()
	fake_beans.img_paths = ["can.png"]
	fake_beans.sfx_paths = ["sfx_notification_discord.ogg"]
	fake_beans.sfx_volume = -12
	fake_beans.is_destroy = true
	fake_beans.is_pickable = true
	fake_beans.scale = randf_range(0.10, 0.25)
	return fake_beans


## True when `arg` names one of the !b variants for other streamers
## (KEVIN_BEANS_VARIANTS) and kevin_channel_extras is off.
static func beans_variant_refused(arg: String) -> bool:
	return KEVIN_BEANS_VARIANTS.has(arg) and not kevin_extras_on()


func spawn_fake_beans(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			args: PackedStringArray = []
		) -> void:
	var fake_beans := fake_beans_param()

	var count: int = 1
	if !args.is_empty():
		# Named variants (other streamers' looks + shout-outs) are Kevin extras.
		if beans_variant_refused(args[0]):
			_kevin_refused("!b %s" % args[0])
			return
		count = ceili( float(args[0]) )
		if count > 100:
			count = randi_range(50, 100)
		
		match args[0]:
			"temptic":
				count = [4, 40, 404].pick_random()
				fake_beans.sfx_paths = ["sfx_notification_discord.ogg"]
				fake_beans.img_paths = [
					"fishBlue.png",
					"fishGray.png",
					"fishGreen.png",
					"fishOrange.png",
					#"fishYellow.png",
					"fishRed.png",
					"fishPink.png",
					"fishPurple.png",
				]
				fake_beans.scale = randf_range(0.6, 0.8)
				await get_tree().create_timer(1.5).timeout
				zero_g()
				var msg = "Say buongiorno to Temptic here -> https://twitch.tv/temptic404 <-"
				_chat(msg)
			"giganzo":
				count = 100
			"jake":
				fake_beans.img_paths = ["pickle.png", "pickle_jar.png"]
				fake_beans.scale = randf_range(0.05, 0.25)
				count = 69
				var msg = "Wishlist Amelorn! by Jake RetroBright <3 -> https://s.team/a/3642760 <-"
				_chat(msg)
			"anihan":
				var rand_idx: int = randi_range(0,1)
				fake_beans.img_paths = [
					[
						"bean_03.png",
						"bean_04.png",
						"bean_05.png",
						"bean_06.png",
					],
					[
						"cheese_01_swiss.png",
						"cheese_02_swiss.png",
						"cheese_03_swiss.png",
						"cheese_04_cheddar.png",
						"cheese_05_provolone.png",
						"cheese_06_gouda.png",
						"cheese_07_gouda.png",
						"cheese_08_muenster.png",
						"cheese_09_colbyjack.png",
						"cheese_10_colbyjack.png",
					]
				][rand_idx]
				fake_beans.scale = [randf_range(3.0, 4.0), randf_range(0.8, 1.0)][rand_idx]
				count = [420, 128][rand_idx]
			"vex":
				fake_beans.img_paths = ["vex.png"]
				fake_beans.scale = randf_range(0.25, 0.35)
				count = 67
				var msg = "BUY Zooika! by Vex667 <3 -> https://s.team/a/2994730 <-"
				_chat(msg)
			"mrwho":
				fake_beans.img_paths = ["Benji1.png", "Benji2.png"]
				fake_beans.scale = randf_range(0.45, 0.65)
				count = 42
				var msg = "Wishlist Benjumping Hopkins! by MrWhoMan (that has average pickels) <3 -> https://s.team/a/4091420 <-"
				_chat(msg)
	
	for i: int in count:
		fake_beans.coll_mask = fake_beans.coll_layer + 0b001
		RS.physic_scene.add_image_bodies(fake_beans)
		if RS.physic_scene.obj_count > RS.physic_scene.SHARD_BODIES_CAP:
			break
		await get_tree().create_timer(0.03).timeout


func spawn_grenade(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			args: PackedStringArray = []
		) -> void:
	var count: int = 1
	if !args.is_empty():
		count = ceili( float(args[0]) )
		if count != 69:
			count = wrapi(count, 0, 6)
	
	for i: int in count:
		RS.physic_scene.spawn_grenade()
		if RS.physic_scene.obj_count >= RS.physic_scene.SHARD_BODIES_CAP + 10:
			break
		await get_tree().create_timer(0.03).timeout


func play_discord_notification(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	RS.play_sfx("", null, PackedStringArray(), "discord")


func add_name_to_scene(
			_from_username: String = "",
			info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	destructibles_names(info.username, 1, 48)


func toggle_music(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	# Kevin's OBS audio input (RSSettings.obs_music_input, default "Mozilla").
	if _kevin_refused("!toggle_music"): return
	if _from_username == "gingerc4t":
		_chat("C'mon gingerc4t!")
	var music_input: String = _obs_name(&"obs_music_input")
	if _obs_hooked("toggle_input_mute", [music_input]): return
	var is_music_input_mute: bool = await RS.no_obs_ws.get_input_mute(music_input)
	RS.no_obs_ws.set_input_mute(music_input, !is_music_input_mute)


func play_mika_system_of_a_down(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	if _kevin_refused("!mika"): return
	_chat("Ask spaghetti recipes to Mika: twitch.tv/mika_shiyu")
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("sfx_chop_suey_by_Mika.ogg")
	$sfx_custom.play()


func play_scawy_dunkaccino(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	if _kevin_refused("!scawy"): return
	_chat("This is scawy fault, ge tell the dude: twitch.tv/scarypastry")
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("mus_dunk-acino-song.mp3")
	$sfx_custom.play()


func play_irad_being_irad(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	if _kevin_refused("!irad"): return
	_chat("I'm going to be on a cigarette break, BRB!")
	_chat("Also ask spaghetti's recipes to Mika: twitch.tv/mika_shiyu")


func play_beginning(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	var path: String = "sfx_jacob_zuma_in_the_beginning_0%d.ogg" % randi_range(1,3)
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder(path)
	$sfx_custom.play()


func play_yippee(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("sfx_yippee.ogg")
	$sfx_custom.play()

func play_fart(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_random_fart()
	$sfx_custom.play()

func play_twist_it(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
	) -> void:
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("twist-it/dick-twist.mp3")
	$sfx_custom.play()

func nuke(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	RS.physic_scene.nuke()


func destructibles_names(username := "", quantity: int = 1, font_size := 96):
	if not RS.settings.names_on_screen_enabled: return
	var user: RSUser
	if username.is_empty() and !RS.user_mng.known.is_empty():
		user = RS.user_mng.known.values().pick_random()
	else:
		user = await RS.user_mng.get_any_user_from_username(username)
	if not user:
		return
	
	var col :=  Color("00ec4f")
	if user.twitch_chat_color != Color.TRANSPARENT:
		col = user.twitch_chat_color
	elif user.custom_chat_color != Color.TRANSPARENT:
		col = user.custom_chat_color
	
	if username == "dawdle" and kevin_extras_on():
		font_size = 32
		quantity *= 10
	
	for _i in quantity:
		await get_tree().process_frame
		RS.physic_scene.generate_text_rigidbody(user.display_name, col, font_size)

func pandano(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	# Kevin's OBS media source (RSSettings.obs_panda_no_media, default "Panda_no").
	if _kevin_refused("!pandano"): return
	var media: String = _obs_name(&"obs_panda_no_media")
	if _obs_hooked("restart_media", [media]): return
	RS.no_obs_ws.restart_media(media)

func whostream(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	var streamers_live_data = await RS.twitcher.get_live_streamers_data()
	var msg: String = "Currently streaming:"
	for key in streamers_live_data.keys():
		msg += " %s" % (RS.user_mng.get_known_user_from_user_id(key).display_name)
	RS.twitcher.chat(msg)
#endregion


## Kevin's OBS scene RSSettings.obs_overlay_scene, source obs_brb_source
## (defaults "Overlay Stream" / "BRB_text"; reward "remove the cig break
## overlay", floating-menu cig button). Gated by kevin_channel_extras.
func toggle_cig_overlay():
	if _kevin_refused("Toggle cig break overlay"): return
	var scene: String = _obs_name(&"obs_overlay_scene")
	var source: String = _obs_name(&"obs_brb_source")
	if _obs_hooked("toggle_item_enabled", [scene, source]): return
	var item_id = await RS.no_obs_ws.get_scene_item_id(scene, source)
	var scene_item_enabled = await RS.no_obs_ws.get_item_enabled(scene, item_id)
	RS.no_obs_ws.set_item_enabled(scene, item_id, !scene_item_enabled)


## Floating-menu cig button: reads Kevin's BRB source (obs_overlay_scene /
## obs_brb_source) and posts a "watch <live known streamer> instead" line.
## Gated by kevin_channel_extras.
func suggest_no_ads(on_cig_break_activation := true) -> void:
	if _kevin_refused("Suggest no ads"): return
	var scene: String = _obs_name(&"obs_overlay_scene")
	var source: String = _obs_name(&"obs_brb_source")
	if _obs_hooked("suggest_no_ads", [scene, source]): return
	if on_cig_break_activation:
		var item_id = await RS.no_obs_ws.get_scene_item_id(scene, source)
		var scene_item_enabled = await RS.no_obs_ws.get_item_enabled(scene, item_id)
		if scene_item_enabled: return
	var streamers_live_data: Dictionary[int, TwitchStream] = await RS.twitcher.get_live_streamers_data()
	if streamers_live_data.is_empty():
		return
	var suggested_streamer_id: int = streamers_live_data.keys().pick_random()
	var streamer: RSUser = RS.user_mng.get_known_user_from_user_id(suggested_streamer_id)
	var msg := """Do not watch the ADS.
	 Excessive ad exposure manipulates behavior, fuels anxiety, and undermines mental well-being by promoting
	unrealistic standards and decision fatigue. Watch twitch.tv/%s instead, they are live NOW!""" % streamer.username
	_chat(msg)


# Live only: a replayed / stale "Turn Stream Off" Power-up must never end the
# stream. True (logged, counted) when refused. Its id stays in paid_seen, so a
# resend is refused the same way.
func _turn_stream_off_refused(data: RSTwitchEventData) -> bool:
	var why := turn_stream_off_stale_reason(data, Time.get_unix_time_from_system())
	if why.is_empty():
		return false
	turn_stream_off_refused += 1
	_log.w("Turn Stream Off NOT started: the event %s (id %s, seq %d). Only fresh live events can end the stream." % [
		why, data.relay_event_id, data.relay_seq])
	return true


## The "Turn Stream Off" Power-up (gate turn_stream_off_power_up_enabled),
## after the freshness check. On-stream wording never says buy / spend /
## purchase / donate (turn_stream_off_message).
func turn_stream_off(data: RSTwitchEventData) -> void:
	_start_turn_stream_off(turn_stream_off_name(null, data), turn_stream_off_message())


## "because <this>." on the countdown banner for the Power-up.
static func turn_stream_off_message() -> String:
	return "they redeemed the %s Power-up" % TURN_STREAM_OFF_POWER_UP


## True while a Turn Stream Off countdown bar is on screen.
func is_turn_stream_off_counting_down() -> bool:
	return is_instance_valid(_turn_stream_off_bar) and not _turn_stream_off_bar.is_queued_for_deletion()


# Starts the countdown banner (no cancel) that ends in stop_streaming, and makes
# sure OBS is connecting meanwhile. While a countdown bar is already up, a
# second trigger does nothing (no second bar, no second StopStream; logged,
# counted in turn_stream_off_overlapping, not in turn_stream_off_started).
func _start_turn_stream_off(who: String, message: String) -> void:
	if is_turn_stream_off_counting_down():
		turn_stream_off_overlapping += 1
		_log.i("Turn Stream Off by %s ignored: a countdown is already running (one StopStream)." % who)
		return
	turn_stream_off_started += 1
	_log.i("Turn Stream Off by %s: OBS StopStream when the countdown ends (no cancel)." % who)
	RS.no_obs_ws.sync_turn_stream_off_connection()
	_turn_stream_off_bar = RS.alert_scene.initialize_stop_streaming(who, message)


## The name the Turn Stream Off banner shows: the event's display name, else
## its login, else the RSUser's, else RSThanks.NO_NAME ("A viewer").
static func turn_stream_off_name(user: RSUser, data: RSTwitchEventData) -> String:
	var who := ""
	if data != null:
		who = data.display_name.strip_edges()
		if who.is_empty():
			who = data.username.strip_edges()
	if who.is_empty() and user != null:
		who = user.display_name.strip_edges() if not user.display_name.strip_edges().is_empty() else user.username.strip_edges()
	return RSThanks.NO_NAME if who.is_empty() else who


## Why a relay "Turn Stream Off" Power-up must NOT end the stream, or "" when
## it is a fresh live event. Fail safe: anything not provably fresh is refused.
## nivek's envelope (overlayrelay.Event: seq, id, kind, data, ts) carries the
## stored row's created_at as "ts" (RFC 3339) for every event, live and
## replayed alike; power-up data has no created_at. So ts
## (relay_ts) is the event's own time, and a replay has its ORIGINAL ts: the
## "relayed long after created_at" check below can't catch replays, the
## replay flag and the age checks do.
##   - relay_replay (delivered with the reconnect backlog before "ready", or
##     flagged replay/backfill): refused, whatever its age.
##   - No usable time: no ts and no data.created_at (or ts unparseable), or a
##     data.created_at that is present but can't be parsed: refused.
##   - Event time t = data.created_at when present (not sent by nivek today),
##     else the envelope ts. Refused when
##     the relay logged it more than TURN_STREAM_OFF_MAX_AGE_S after created_at (both
##     nivek server times), when it is that much older than the newest relay
##     event seen on the connection (server to server), when it is that old by
##     the local clock `now`, or more than TURN_STREAM_OFF_MAX_FUTURE_S in the future.
static func turn_stream_off_stale_reason(data: RSTwitchEventData, now: float) -> String:
	if data == null:
		return "has no data"
	if data.relay_replay:
		return "was replayed (reconnect backlog, or flagged replay/backfill)"
	var created := -1.0
	if not data.created_at.strip_edges().is_empty():
		created = RSSlots.slots_parse_time(data.created_at)
		if created < 0.0:
			return "has an unparseable created_at"
	var ts := data.relay_ts
	if created < 0.0 and ts < 0.0:
		return "has no usable timestamp (no created_at, no server ts)"
	if created >= 0.0 and ts >= 0.0 and ts - created > TURN_STREAM_OFF_MAX_AGE_S:
		return "was relayed %.0f s after it was created" % (ts - created)
	var t := created if created >= 0.0 else ts
	if data.relay_newest_ts >= 0.0 and data.relay_newest_ts - t > TURN_STREAM_OFF_MAX_AGE_S:
		return "is %.0f s older than the newest relay event" % (data.relay_newest_ts - t)
	if now - t > TURN_STREAM_OFF_MAX_AGE_S:
		return "is %.0f s old" % (now - t)
	if t - now > TURN_STREAM_OFF_MAX_FUTURE_S:
		return "is timestamped %.0f s in the future" % (t - now)
	return ""


## End of the Turn Stream Off countdown (RSAlertOverlay): OBS StopStream.
func stop_streaming():
	_log.i("Turn Stream Off countdown over: stopping the stream in OBS.")
	RS.no_obs_ws.stop_stream()


func raid_kani(user: RSUser, data: RSTwitchEventData):
	var kani_rs_user: RSUser = await RS.user_mng.get_any_user_from_username("kani_dev")
	RS.alert_scene.initialize_raid(user, kani_rs_user, data.user_input)


#func raid_a_random_streamer_from_the_user_list():
	#var streamers_live_data = await RS.twitcher.get_live_streamers_data()
	#RS.wheel_of_random.streamers_live_data = streamers_live_data
	#RS.wheel_of_random.spin_for_streamers()


func save_all_scenes_and_scripts():
	pass

func open_useless_website():
	OS.shell_open("https://theuselessweb.com/")
func open_browser_history():
	# Hardcoded Windows Brave path: a logged no-op elsewhere.
	if OS.get_name() != "Windows":
		_log.i("open browser history: Windows only (Brave path), skipped on %s" % OS.get_name())
		return
	OS.execute("C:/Program Files/BraveSoftware/Brave-Browser/Application/brave.exe", ['brave://history'])
func beer_nye_the_science_guy():
	if not is_instance_valid(video_player):
		_log.e("Beer Nye: no VideoStreamPlayer assigned on RSCustom")
		return
	var video_resource := ResourceLoader.load("res://local_res/beer-nye.ogv") as VideoStream
	if video_resource == null:
		_log.e("Beer Nye: could not load res://local_res/beer-nye.ogv")
		return
	# The player sits hidden in rs_main.tscn, so it has to be revealed for the
	# playthrough and put back afterwards.
	if not video_player.finished.is_connected(_on_beer_nye_finished):
		video_player.finished.connect(_on_beer_nye_finished)
	video_player.get_parent().visible = true
	video_player.stream = video_resource
	video_player.show()
	video_player.play()
func _on_beer_nye_finished():
	video_player.get_parent().visible = false
	video_player.hide()


# "Jumpscare woman" Bits reward: flash a centered image and a scream together,
# then cut both after JUMPSCARE_WOMAN_SECONDS. The image and sfx live on their own
# CanvasLayer (JumpscareLayer, layer=128 in rs_main.tscn) so the image sits above
# every panel; audio ignores visibility, so the player is stopped by hand. A
# direct re-trigger while already showing is ignored (same guard shape as
# let_it_snow). The paid paths never hit that guard: they run through
# jumpscare_queue, which awaits this function (it returns after the hide). If
# the queue's watchdog gives up on a scare, abort_jumpscare() hides it and this
# coroutine returns quietly when it resumes (generation check).
#
# The assets are pre-assigned in _prime_jumpscare() at boot so nothing is loaded
# or decoded on the hot path -- that decode hitch is what made the scream trail
# the image. As a fallback (prime skipped because an asset was missing at boot),
# load them here so the reward still fires.
func jumpscare_woman() -> void:
	if not is_instance_valid(jumpscare_image) or not is_instance_valid(jumpscare_sfx):
		_log.e("Jumpscare woman: image/sfx node not assigned on RSCustom")
		return
	if jumpscare_image.get_parent().visible:
		return
	if jumpscare_image.texture == null or jumpscare_sfx.stream == null:
		var tex := ResourceLoader.load(JUMPSCARE_WOMAN_IMAGE) as Texture2D
		var snd := ResourceLoader.load(JUMPSCARE_WOMAN_SFX) as AudioStream
		if tex == null or snd == null:
			_log.e("Jumpscare woman: could not load %s or %s" % [JUMPSCARE_WOMAN_IMAGE, JUMPSCARE_WOMAN_SFX])
			return
		jumpscare_image.texture = tex
		jumpscare_sfx.stream = snd
	# Not bumped here (only abort_jumpscare bumps it), so the normal path is
	# unchanged; a stale gen means this scare was aborted meanwhile.
	var gen: int = _jumpscare_gen
	# Kick the scream first and give it a short lead so its output latency is
	# spent before the image appears -- the two then land together instead of the
	# sound trailing the image.
	jumpscare_sfx.play()
	await get_tree().create_timer(JUMPSCARE_WOMAN_AUDIO_LEAD).timeout
	if gen != _jumpscare_gen:
		return
	jumpscare_image.get_parent().visible = true
	var show_s: float = jumpscare_seconds_override if jumpscare_seconds_override > 0.0 else float(JUMPSCARE_WOMAN_SECONDS)
	await get_tree().create_timer(show_s).timeout
	if gen != _jumpscare_gen:
		return
	jumpscare_sfx.stop()
	jumpscare_image.get_parent().visible = false


# Abort hook of both paid jumpscare entries (RSEffects.Entry.abort), called only
# by jumpscare_queue's watchdog when it abandons a scare: stops the scream and
# hides the face so the next queued scare isn't swallowed by the visible guard.
# Bumps _jumpscare_gen so the abandoned jumpscare_woman() coroutine, when its
# timer fires, neither shows the face (aborted during the audio lead) nor hides
# or silences a newer scare.
func abort_jumpscare() -> void:
	_jumpscare_gen += 1
	jumpscare_aborts += 1
	var was_visible: bool = is_instance_valid(jumpscare_image) and jumpscare_image.get_parent().visible
	_log.w("Jumpscare aborted by the queue watchdog (face was %s); stopping the scream and hiding it" % ("showing" if was_visible else "not showing"))
	if is_instance_valid(jumpscare_sfx):
		jumpscare_sfx.stop()
	if is_instance_valid(jumpscare_image):
		jumpscare_image.get_parent().visible = false


# Preload the jumpscare assets and wake the audio device once at boot. On Linux
# especially, the very first sound after the app has been idle can lag ~200ms
# while the audio device resumes -- an inaudible warmup pays that cost here, off
# stream, so the first real redemption is in sync. Called (unawaited) from start().
func _prime_jumpscare() -> void:
	if not is_instance_valid(jumpscare_image) or not is_instance_valid(jumpscare_sfx):
		return
	var tex := ResourceLoader.load(JUMPSCARE_WOMAN_IMAGE) as Texture2D
	var snd := ResourceLoader.load(JUMPSCARE_WOMAN_SFX) as AudioStream
	if tex == null or snd == null:
		_log.e("Jumpscare woman: could not preload %s or %s" % [JUMPSCARE_WOMAN_IMAGE, JUMPSCARE_WOMAN_SFX])
		return
	jumpscare_image.texture = tex
	jumpscare_sfx.stream = snd
	var restore_db := jumpscare_sfx.volume_db
	jumpscare_sfx.volume_db = -80.0
	jumpscare_sfx.play()
	await get_tree().create_timer(0.2).timeout
	jumpscare_sfx.stop()
	jumpscare_sfx.volume_db = restore_db


## "Hydration Check" channel-point reward: the water fill (RSHydration). Custom
## media the streamer named like this reward still plays, together with the water:
## it did before the title became a built-in one, which otherwise wins over it.
func hydration_check() -> void:
	if is_instance_valid(RS.custom_media_player):
		RS.custom_media_player.play_reward(RSHydration.REWARD_TITLE)
	await RS.hydration.play()


#region Cheer! forwarders (see RSCheer)
func cheer_reward_title() -> String:
	return RS.cheer.cheer_reward_title()


func is_cheer_running() -> bool:
	return RS.cheer.is_cheer_running()


func is_cheer_queued() -> bool:
	return RS.cheer.is_cheer_queued()


func cheer_audio_seconds() -> float:
	return RS.cheer.cheer_audio_seconds()


func cheer() -> void:
	await RS.cheer.cheer()
#endregion


#region Slots forwarders (see RSSlots)
func is_slots_running() -> bool:
	return RS.slots.is_slots_running()


func is_slots_queued() -> bool:
	return RS.slots.is_slots_queued()


func slots_pending_spin_id() -> String:
	return RS.slots.slots_pending_spin_id()


func slots_run_seconds(win: bool, tier: int = RSSlots.SLOTS_TIER_WIN) -> float:
	return RS.slots.slots_run_seconds(win, tier)


func on_slots_spun(payload: Dictionary, ctx: Dictionary = {}) -> void:
	RS.slots.on_slots_spun(payload, ctx)


func slots_spin(data: Dictionary) -> void:
	RS.slots.slots_spin(data)


static func slots_parse(payload: Dictionary) -> Dictionary:
	return RSSlots.slots_parse(payload)


static func slots_stale_reason(created_at: String, ctx: Dictionary, now: float) -> String:
	return RSSlots.slots_stale_reason(created_at, ctx, now)


static func slots_parse_time(s: String) -> float:
	return RSSlots.slots_parse_time(s)


static func slots_clean_text(s: String, max_len: int = SLOTS_TEXT_MAX) -> String:
	return RSSlots.slots_clean_text(s, max_len)


static func slots_amount_text(amount: int, unit: String) -> String:
	return RSSlots.slots_amount_text(amount, unit)


static func slots_glow_overflow() -> Vector2:
	return RSSlots.slots_glow_overflow()


static func slots_inset() -> Vector2:
	return RSSlots.slots_inset()


static func slots_layout(vp: Vector2) -> Dictionary:
	return RSSlots.slots_layout(vp)
#endregion


func play_smoke_chirp_sound():
	$sfx_custom.stop()
	$sfx_custom.stream = ResourceLoader.load("res://local_res/smoke-detector-chirp.ogg") as AudioStream
	$sfx_custom.play()
func open_silent_itch_io_page():
	pass
func play_carbrix_or_woop():
	pass
func play_kerker():
	OS.execute("C:\\Users\\Dario\\Desktop\\Kerker.exe", [])


func change_stream_title(data: RSTwitchEventData) -> void:
	var title = "%s - %s"%[data.user_input, data.username]
	var body := TwitchModifyChannelInformation.Body.new()
	body.title = title
	RS.twitcher.api.modify_channel_information(body, str(RS.settings.broadcaster_id))


func iRad_follow_somebody(_data: RSTwitchEventData):
	pass
	# RS.twitcher.api.get_followed_channels(


func tts(text: String, localization := "en_GB") -> void:
	var voices = DisplayServer.tts_get_voices()
	if not voices: return
	#print("================ TTS =================")
	#for i in voices.size():
		#var v = voices[i]
		#print("(%s)%s: %s" % [i, v.language, v.name])
	
	await get_tree().create_timer(0.75).timeout
	var speed = 1 #randf_range(0.9, 1.1)
	var pitch = 1 #randf_range(0.3, 0.4)
	var voice_ids = []
	for v: Dictionary in voices:
		if v.language == localization:
			voice_ids.append(v.id)
	var voice_id
	if voice_ids.is_empty():
		voice_id = voices.pick_random().id
	else:
		voice_id = voice_ids.pick_random()
	speak_tts(text, voice_id, pitch, speed)


## DisplayServer.tts_speak at the "Effects volume" (TTS skips the audio buses,
## so the slider scales its 0..100 volume argument instead: RSSfx.tts_volume,
## 100 at 100 %). At 0 % nothing is spoken: the call is skipped rather than
## passing 0, whose meaning is up to each platform's TTS engine (Linux
## speech-dispatcher maps 0..100 to its own -100..100 scale). Returns the volume
## passed, or 0 when skipped.
func speak_tts(text: String, voice_id: String, pitch: float = 1.0, rate: float = 1.0) -> int:
	var volume: int = RSSfx.tts_volume()
	if volume <= 0:
		_log.i("TTS skipped: Effects volume is 0%")
		return 0
	if tts_hook.is_valid():
		tts_hook.call(text, voice_id, volume, pitch, rate)
	else:
		DisplayServer.tts_speak(text, voice_id, volume, pitch, rate)
	return volume


func yag_welcome_back():
	for i in 10:
		beans("theyagich")
		await get_tree().process_frame
	await get_tree().create_timer(1).timeout
	tts("The Yagich welcomes the streamer back!")


func let_it_snow(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	if RS.manadono_snow.visible:
		return
	
	# The snow is generic; the shout-out to Manadono is a Kevin extra.
	if kevin_extras_on():
		_chat("Manadono has snow in the overlay, check it out: twitch.tv/manadono")
	RS.manadono_snow.show()
	await get_tree().create_timer(10.0).timeout
	RS.manadono_snow.hide()
