extends Node
class_name RSCustom

static var _log: TwitchLogger = TwitchLogger.new(&"RSCustom")

const STREAM_OVERLAY_SCENE = "Overlay Stream"
# const STREAM_OVERLAY_VIDEOS = "Overlay Videos"

# "Jumpscare woman" Bits reward (see jumpscare_woman): a centered image plus a
# scream, both cut after JUMPSCARE_WOMAN_SECONDS. Assets live under res://local_res.
const JUMPSCARE_WOMAN_IMAGE := "res://local_res/scary-face-scaled.jpg"
const JUMPSCARE_WOMAN_SFX := "res://local_res/scream-clipped.ogg"
const JUMPSCARE_WOMAN_SECONDS := 1
# Head start the scream gets before the image is shown, to hide its output
# latency. Bump this up if the sound still trails, down if it now leads.
const JUMPSCARE_WOMAN_AUDIO_LEAD := 0.05

# Follow / raid / sub alert (see show_event_alert): a text banner at the top of
# the screen plus the existing sfx/discord sound. Independent of the "Names on
# screen" toggle; gated by RS.settings.event_alerts_enabled.
const EVENT_ALERT_GROUP := &"rs_event_alert"
const EVENT_ALERT_SFX := "discord" # node name under RSMain's %sfx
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

# "Cheer!" channel-point reward (see cheer): applause plus five cheerleaders that
# rise from the bottom edge, bounce, and drop away when the applause ends.
# Generic (not behind kevin_channel_extras). The reward title is
# RS.settings.cheer_reward_title, falling back to CHEER_REWARD_TITLE when empty.
const CHEER_REWARD_TITLE := "Cheer!"
const CHEER_DIR := "res://local_res/cheer/"
const CHEER_SFX := CHEER_DIR + "applause.mp3"
const CHEER_LAYOUT := CHEER_DIR + "layout.json"
const CHEER_GIRL_FILES := [
	"cheer_girl_1_pink.png",
	"cheer_girl_2_blue.png",
	"cheer_girl_3_yellow.png",
	"cheer_girl_4_purple.png",
	"cheer_girl_5_orange.png",
]
# Left edge of each PNG in the original 1280x720 composition (layout.json
# crop_xyxy[0]). Used when layout.json is missing or unreadable.
const CHEER_FALLBACK_X := [0.0, 259.0, 434.0, 727.0, 959.0]
const CHEER_SPRITE_SCALE := 0.5 # the PNGs are 2x; 0.5 gives the ~1280 px wide original
# Just above the follow/raid/sub alerts (EVENT_ALERT_LAYER = 100, top of the
# screen; the cheerleaders sit at the bottom) and below JumpscareLayer (128).
const CHEER_LAYER := 101
const CHEER_GROUP := &"rs_cheer"
const CHEER_RISE := 0.45
const CHEER_DROP := 0.45
const CHEER_STAGGER := 0.15 # max random delay per girl for the rise and the drop
const CHEER_FALLBACK_SECONDS := 5.0 # lifetime if the applause can't be loaded
# Per-girl bounce, in original-composition pixels; height and period are random.
const CHEER_BOUNCE_MIN := 14.0
const CHEER_BOUNCE_MAX := 44.0
const CHEER_BOUNCE_PERIOD_MIN := 0.38
const CHEER_BOUNCE_PERIOD_MAX := 0.62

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
# the panel size, centred on it) and CPUParticles2D sparkles over it.
const SLOTS_GLOW_SPREAD := 1.6
const SLOTS_GLOW_COLOR := Color("ffbf3a")
const SLOTS_SPARKLE_AMOUNT := 40
const SLOTS_SPARKLE_LIFETIME := 0.9 # seconds, not scaled by slots_seconds_scale
# Sounds (original, synthesized; see docs/FEATURES.md). spin.ogg has the three
# reel-stop clunks baked in at SLOTS_REEL_STOPS; win.ogg plays at the reveal of
# a win. A loss gets no sound beyond the spin.
const SLOTS_DIR := "res://local_res/slots/"
const SLOTS_SFX_SPIN := SLOTS_DIR + "spin.ogg"
const SLOTS_SFX_WIN := SLOTS_DIR + "win.ogg"
# Volume of the spin and win players: 40% amplitude, 20*log10(0.4), about
# -8 dB. Only the slots players; Cheer!, alerts and the buses are untouched.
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
const SLOTS_REEL_STOPS := [1.0, 1.4, 1.8] # reels stop left to right
const SLOTS_REVEAL := 1.85 # result text shown
const SLOTS_LOSE_DIM := 0.2
const SLOTS_LOSE_HOLD := 1.0
const SLOTS_WIN_FLASH := 0.75 # gold border pulse + reel flash, three times
const SLOTS_WIN_HOLD := 2.0
const SLOTS_OUT := 0.4
const SLOTS_SPIN_RATE := 14.0 # symbols scrolled per second of reel run
const SLOTS_GOLD := Color("ffd23f")

@export var video_player: VideoStreamPlayer
@export var jumpscare_image: TextureRect
@export var jumpscare_sfx: AudioStreamPlayer
@export var file_dialog: FileDialog

## Times show_event_alert requested its sfx (read by tests/smoke_all.gd).
var event_alert_sfx_plays := 0
var _event_alert_seq := 0

## Cheer runs started and redemptions dropped (read by tests/smoke_all.gd).
var cheer_plays := 0
var cheer_dropped := 0
## Tests only: > 0 shortens every cheer run to this many seconds.
var cheer_seconds_override := 0.0
var _cheer_active := false
var _cheer_queued := false
var _cheer_loaded := false
var _cheer_textures: Array[Texture2D] = []
var _cheer_x: Array[float] = []
var _cheer_sfx: AudioStream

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
## Tests only: every slots duration is multiplied by this (> 0).
var slots_seconds_scale := 1.0
var _slots_layer: CanvasLayer
var _slots_sfx_loaded := false
var _slots_spin_sfx: AudioStream
var _slots_win_sfx: AudioStream
var _slots_pending: Dictionary = {}
var _slots_seen: Dictionary = {} # spin_id -> true, in insertion order
static var _slots_time_re: RegEx

func start():
	_log.i("Started")
	RS.twitcher.received_chat_message.connect(on_chat)
	RS.twitcher.channel_points_redeemed.connect(on_channel_points_redeemed)
	RS.twitcher.followed.connect(on_followed)
	RS.twitcher.raided.connect(on_raided)
	RS.twitcher.subscribed.connect(on_subscribed)
	# Cheers come from the nivek relay when configured, else direct from Twitch.
	RS.cheer_source().cheered.connect(on_cheered)
	# Custom Power-ups exist only on the relay -- twitcher has no equivalent event.
	if RS.nivek_relay:
		RS.nivek_relay.power_up_redeemed.connect(on_power_up)
		# Twitch Extension Bits interactions -- relay-only, like power-ups.
		RS.nivek_relay.extension_interaction.connect(on_extension_interaction)
		# Slot machine spins -- relay-only, generic (not Kevin-specific).
		RS.nivek_relay.slots_spun.connect(on_slots_spun)
	RS.twitcher.connected_to_twitch.connect(add_commands)
	RS.twitcher.first_session_message.connect(on_first_session_message)
	# Warm the jumpscare assets + audio device off the hot path (unawaited).
	_prime_jumpscare()
	# Load the cheer sprites + applause once at boot, not on the first redemption.
	_cheer_load_assets.call_deferred()
	# Same for the slots spin / win sounds.
	_slots_load_sfx.call_deferred()

func add_commands() -> void:
	_cmd("add_me", RS.user_mng._on_user_request_add, "Adds you to the known users of the Ridiculous Stream.")
	_cmd("discord", discord, "Get an invite to the best discord server ever, with so many channels!")
	_cmd("c_source", c_source, "Get a link to Finisfine voice acting master class.")
	_cmd("knock", knock, "knock")
	_cmd("pandano", pandano, "Complain about pandacoder with our truly Jern!")
	_cmd("whostream", whostream, "Shows who, in the known users, is streaming at the moment.")
	_cmd("d", play_discord_notification, "Plays a discord notification.")
	_cmd("quack", RS.play_sfx.bind("quack"), "Quack!")
	_cmd("toggle_music", toggle_music, "Vex667 can toggle the music on stream. You too!")
	_cmd("mika", play_mika_system_of_a_down, "System of a down is like... by Mika_Shiyu")
	_cmd("scawy", play_scawy_dunkaccino, "What's my name? Scawy Pastry!")
	_cmd("irad", play_irad_being_irad, "How it is to be like the streamer?")
	_cmd("beginning", play_beginning, "Plays \"In the beginning\".")
	_cmd("yippee", play_yippee, "Plays \"Yippee!\".")
	_cmd("fart", play_fart, "Plays a random fart sound")
	_cmd("twist_it", play_twist_it, "Plays twist it sound effect")

	_cmd("b", spawn_fake_beans, "Those beans are fake!", 0, 1)
	_cmd("n", add_name_to_scene, "Add your smol name to the stream.")
	_cmd("shake", shake_bodies, "These beans on stream need shaking!")
	_cmd("snow", let_it_snow, "Manadono has snow on stream, we have our snow at home!")
	_cmd("laser", laser, "Laseeeeeeerrsss!", 0, 1)
	_cmd("nuke", nuke, "Too many beans, too many...")
	_cmd("zeroG", zero_g, "Beans in space!", 0, -1, ["zerog", "0g", "0G"])
	_cmd("g", spawn_grenade, "Spawn grenades on stream", 0, 1, ["grenade", "granade", "grandma", "grenades"])

	_log.i("Command added to the handler.")


func _cmd(
		cmd_name: String,
		callback: Callable,
		description: String,
		args_min: int = 0,
		args_max: int = -1,
		aliases: Array[String] = []
	) -> void:
	var cmd: TwitchCommand = RS.twitcher.add_command(cmd_name, callback, args_min, args_max)
	cmd.description = description
	for alias in aliases:
		cmd.add_alias(alias)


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
	_log.i("Channel points redeemed. %s -> %s" % [data.username, data.reward_title] )
	var user: RSUser = await RS.user_mng.get_any_user_from_username(data.username)
	#if await !RS.no_obs_ws.is_stream_on: chat_on_stream_off(data.username); return
	# Generic rewards: overlay-only effects with no channel names, OBS sources,
	# local programs or channel-specific assets.
	match data.reward_title:
		"beans": beans(data.username)
		"Give advice": RS.vetting.custom_rewards_vetting(give_advice, data)
		"Get advice": get_advice(data)
		"Force raid a random streamer": RS.alert_scene.wheel_of_random_raid(user, data.user_input)
		"Change Stream Title": RS.vetting.custom_rewards_vetting(change_stream_title, data)
		"Granades!": RS.physic_scene.spawn_grenade()
		"fart": play_fart()
		_ when data.reward_title == cheer_reward_title(): cheer()
		_:
			if RS.settings.kevin_channel_extras:
				_on_kevin_channel_reward(user, data)


# Kevin's channel-specific channel-point rewards (OBS sources, named streamers,
# Windows paths, local_res assets). Only reached when kevin_channel_extras is set.
func _on_kevin_channel_reward(user: RSUser, data: RSTwitchEventData) -> void:
	match data.reward_title:
		"open useless website": open_useless_website()
		"open browser history": open_browser_history()
		"remove the cig break overlay": toggle_cig_overlay()
		"Shut down stream": alert_on_stop_streaming(user, data)
		"Raid kani_dev": raid_kani(user, data)
		"Impersonate iRadDev": RS.vetting.custom_rewards_vetting(impersonate_iRad, data)
		"Do it!": play_doit()
		"Toggle mute mic on stream":
			if user.username == "trickylady":
				var messages: Array[String] = [
					"C'mon Tricky!",
					"Seems out Tricky has nothing to do in her life. Nothing at all.",
				]
				RS.twitcher.chat(messages.pick_random() )
			RS.no_obs_ws.toggle_mic_mute()
		"Change streamer colour": change_streamer_colour(data.user_input)
		"Beer Nye!": beer_nye_the_science_guy()
		"smoke chirp": play_smoke_chirp_sound()


func on_followed(data: RSTwitchEventData):
	show_event_alert(&"follow", "%s just followed!" % _event_name(data.display_name, data.username), EVENT_ALERT_COLOR_FOLLOW)
	destructibles_names(data.username)
func on_raided(data: RSTwitchEventData):
	var raider_username = data.from_broadcaster_username
	var raider := _event_name(data.from_broadcaster_display_name, raider_username)
	var viewers_txt := "1 viewer" if data.viewers == 1 else "%d viewers" % data.viewers
	show_event_alert(&"raid", "%s is raiding with %s!" % [raider, viewers_txt], EVENT_ALERT_COLOR_RAID)
	destructibles_names(raider_username, data.viewers)
func on_subscribed(data: RSTwitchEventData):
	var who := _event_name(data.display_name, data.username)
	var tier: int = maxi(data.tier / 1000, 1) # EventSub sends "1000"/"2000"/"3000"
	var text: String = "%s got a gifted Tier %d sub!" % [who, tier] if data.is_gift \
		else "%s subscribed at Tier %d!" % [who, tier]
	show_event_alert(&"sub", text, EVENT_ALERT_COLOR_SUB)
func on_cheered(data: RSTwitchEventData):
	var who := data.display_name if not data.display_name.is_empty() else data.username
	_log.i("Cheer: %d bits from %s (anon=%s)" % [data.bits, who, data.is_anonymous])
	# Starter reaction so a cheer visibly does something on the overlay. Spawns the
	# cheerer's name as physics text, roughly scaled by bits. TODO(kevin): art-direct
	# this into the real cheer alert (dedicated scene/animation/sfx).
	if data.is_anonymous or data.username.is_empty():
		return
	var quantity: int = clampi(data.bits / 100, 1, 20)
	destructibles_names(data.username, quantity)

# Custom Power-ups arrive via the nivek relay. Dispatch on the power-up's title
# Exactly like on_channel_points_redeemed does for reward_title. Add a case per power-up
func on_power_up(data: RSTwitchEventData):
	_log.i("Power-up: '%s' (%d bits) from %s" % [data.power_up_title, data.bits, data.username])
	# These titles are Kevin's channel's power-ups.
	if not RS.settings.kevin_channel_extras:
		_log.i("Power-up '%s' ignored: kevin_channel_extras is off" % data.power_up_title)
		return
	match data.power_up_title:
		# Test power-up: same behavior as the "!b 69" chat command (69 fake beans).
		"A mullion beanz":
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
			spawn_fake_beans("", null, PackedStringArray(["69"]))
		"jumpscare":
			jumpscare_woman()
		_:
			_log.i("Unmapped power-up '%s' -- add a case in on_power_up()" % data.power_up_title)

# Twitch Extension Bits interactions arrive via the nivek relay. Dispatch on the
# product SKU, exactly like on_power_up does for power_up_title. Add a case per
# Bits product defined in the Twitch developer console. (Follow-up: move this map
# out of code into per-broadcaster config so it's redistributable.)
func on_extension_interaction(data: RSTwitchEventData):
	_log.i("Extension: sku='%s' (%d bits)" % [data.product_sku, data.bits])
	# This SKU map is Kevin's extension products.
	if not RS.settings.kevin_channel_extras:
		_log.i("Extension SKU '%s' ignored: kevin_channel_extras is off" % data.product_sku)
		return
	match data.product_sku:
		# Test product: same behavior as the "!b 69" chat command (69 fake beans).
		"test_beans":
			spawn_fake_beans("", null, PackedStringArray(["69"]))
		# Bits reward: a centered scary image + a scream, both cut after 1.5s.
		"jumpscare_woman":
			jumpscare_woman()
		_:
			_log.i("Unmapped SKU '%s' -- add a case in on_extension_interaction()" % data.product_sku)

func add_notification_scene(user: RSUser) -> void:
	if not RS.settings.chat_notifications_enabled: return
	var new_notif_inst = RSGlobals.msg_notif_pack.instantiate()
	RS.add_child(new_notif_inst)
	new_notif_inst.start(user)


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
## one in its slot. The sfx plays only when no other alert is live. The label is
## not in the "UI" group and ignores the mouse, so it stays click-through.
## Returns the layer, or null when RS.settings.event_alerts_enabled is off.
func show_event_alert(kind: StringName, text: String, color: Color) -> CanvasLayer:
	if not RS.settings.event_alerts_enabled: return null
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
		oldest.queue_free()
	_event_alert_seq += 1

	var layer := CanvasLayer.new()
	layer.name = "EventAlert"
	layer.layer = EVENT_ALERT_LAYER
	layer.set_meta("event_kind", kind)
	layer.set_meta("slot", slot)
	layer.set_meta("seq", _event_alert_seq)
	layer.add_to_group(EVENT_ALERT_GROUP)

	var lb := Label.new()
	lb.name = "lb_event_alert"
	lb.text = text
	lb.mouse_filter = Control.MOUSE_FILTER_IGNORE
	lb.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	# Overlong names get an ellipsis instead of widening the label off-screen.
	lb.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	lb.add_theme_font_size_override("font_size", EVENT_ALERT_FONT_SIZE)
	lb.add_theme_color_override("font_color", color)
	lb.add_theme_color_override("font_outline_color", Color.BLACK)
	lb.add_theme_constant_override("outline_size", 16)
	lb.set_anchors_preset(Control.PRESET_TOP_WIDE)
	lb.offset_top = EVENT_ALERT_TOP + slot * EVENT_ALERT_SPACING
	lb.offset_bottom = lb.offset_top + EVENT_ALERT_SPACING
	lb.modulate.a = 0.0
	layer.add_child(lb)
	add_child(layer)

	var tw := layer.create_tween()
	tw.tween_property(lb, "modulate:a", 1.0, EVENT_ALERT_FADE)
	tw.tween_interval(EVENT_ALERT_HOLD)
	tw.tween_property(lb, "modulate:a", 0.0, EVENT_ALERT_FADE)
	tw.tween_callback(layer.queue_free)

	# One sound per burst: only an alert that starts while none is live plays it.
	if live.is_empty():
		event_alert_sfx_plays += 1
		RS.play_sfx("", null, PackedStringArray(), EVENT_ALERT_SFX)
	_log.i("Event alert (%s): %s" % [kind, text])
	return layer


func parse_tts_command(_info: TwitchCommandInfo = null, args := [], localizazion := "") -> void:
	var text = " ".join(args)
	if localizazion.is_empty():
		localizazion = ["en_GB","en_US","it_IT","es_ES","fr_FR","de_DE","pl_PL","ru_RU"].pick_random()
	tts(text, localizazion)

func play_doit():
	RS.no_obs_ws.restart_media("do_it_%s.mp4" % randi_range(1,3))


func change_streamer_colour(user_input: String) -> void:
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
	RS.no_obs_ws.set_item_filter_setting("Cam-cutout", "Colour Correction", settings_cutout)
	RS.no_obs_ws.set_item_filter_setting("Cam-composite", "Colour Correction", settings_composite)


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
	RS.play_sfx("", null, PackedStringArray(), "discord")
	var msg = "Join Discord: https://discord.gg/4YhKaHkcMb"
	RS.twitcher.chat(msg)


func c_source(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("sfx_scissors.ogg")
	$sfx_custom.play()
	var msg = "Check out Trickylady first published game with finisfine special guest: https://trickylady.itch.io/the-exam-scam"
	RS.twitcher.chat(msg)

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


func spawn_fake_beans(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			args: PackedStringArray = []
		) -> void:
	var fake_beans := RSBeansParam.new()
	fake_beans.img_paths = ["can.png"]
	fake_beans.sfx_paths = ["sfx_notification_discord.ogg"]
	fake_beans.sfx_volume = -12
	fake_beans.is_destroy = true
	fake_beans.is_pickable = true
	fake_beans.scale = randf_range(0.10, 0.25)
	
	var count: int = 1
	if !args.is_empty():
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
				RS.twitcher.chat(msg)
			"giganzo":
				count = 100
			"jake":
				fake_beans.img_paths = ["pickle.png", "pickle_jar.png"]
				fake_beans.scale = randf_range(0.05, 0.25)
				count = 69
				var msg = "Wishlist Amelorn! by Jake RetroBright <3 -> https://s.team/a/3642760 <-"
				RS.twitcher.chat(msg)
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
				RS.twitcher.chat(msg)
			"mrwho":
				fake_beans.img_paths = ["Benji1.png", "Benji2.png"]
				fake_beans.scale = randf_range(0.45, 0.65)
				count = 42
				var msg = "Wishlist Benjumping Hopkins! by MrWhoMan (that has average pickels) <3 -> https://s.team/a/4091420 <-"
				RS.twitcher.chat(msg)
	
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
	if _from_username == "gingerc4t":
		RS.twitcher.chat("C'mon gingerc4t!")
	var is_mozilla_input_mute: bool = await RS.no_obs_ws.get_input_mute("Mozilla")
	RS.no_obs_ws.set_input_mute("Mozilla", !is_mozilla_input_mute)


func play_mika_system_of_a_down(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	RS.twitcher.chat("Ask spaghetti recipes to Mika: twitch.tv/mika_shiyu")
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("sfx_chop_suey_by_Mika.ogg")
	$sfx_custom.play()


func play_scawy_dunkaccino(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	RS.twitcher.chat("This is scawy fault, ge tell the dude: twitch.tv/scarypastry")
	$sfx_custom.stop()
	$sfx_custom.stream = RS.loader.load_sfx_from_sfx_folder("mus_dunk-acino-song.mp3")
	$sfx_custom.play()


func play_irad_being_irad(
			_from_username: String = "",
			_info: TwitchCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	RS.twitcher.chat("I'm going to be on a cigarette break, BRB!")
	RS.twitcher.chat("Also ask spaghetti's recipes to Mika: twitch.tv/mika_shiyu")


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
	
	if username == "dawdle":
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
	RS.no_obs_ws.restart_media("Panda_no")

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


func toggle_cig_overlay():
	var item_id = await RS.no_obs_ws.get_scene_item_id(STREAM_OVERLAY_SCENE, "BRB_text")
	var scene_item_enabled = await RS.no_obs_ws.get_item_enabled(STREAM_OVERLAY_SCENE, item_id)
	RS.no_obs_ws.set_item_enabled(STREAM_OVERLAY_SCENE, item_id, !scene_item_enabled)


func suggest_no_ads(on_cig_break_activation := true) -> void:
	if on_cig_break_activation:
		var item_id = await RS.no_obs_ws.get_scene_item_id(STREAM_OVERLAY_SCENE, "BRB_text")
		var scene_item_enabled = await RS.no_obs_ws.get_item_enabled(STREAM_OVERLAY_SCENE, item_id)
		if scene_item_enabled: return
	var streamers_live_data: Dictionary[int, TwitchStream] = await RS.twitcher.get_live_streamers_data()
	if streamers_live_data.is_empty():
		return
	var suggested_streamer_id: int = streamers_live_data.keys().pick_random()
	var streamer: RSUser = RS.user_mng.get_known_user_from_user_id(suggested_streamer_id)
	var msg := """Do not watch the ADS.
	 Excessive ad exposure manipulates behavior, fuels anxiety, and undermines mental well-being by promoting
	unrealistic standards and decision fatigue. Watch twitch.tv/%s instead, they are live NOW!""" % streamer.username
	RS.twitcher.chat(msg)


func alert_on_stop_streaming(user: RSUser, data: RSTwitchEventData):
	RS.alert_scene.initialize_stop_streaming(user, data.user_input)


func stop_streaming():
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
# re-trigger while already showing is ignored (same guard shape as let_it_snow).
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
	# Kick the scream first and give it a short lead so its output latency is
	# spent before the image appears -- the two then land together instead of the
	# sound trailing the image.
	jumpscare_sfx.play()
	await get_tree().create_timer(JUMPSCARE_WOMAN_AUDIO_LEAD).timeout
	jumpscare_image.get_parent().visible = true
	await get_tree().create_timer(JUMPSCARE_WOMAN_SECONDS).timeout
	jumpscare_sfx.stop()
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


#region Cheer! reward
## Reward title that triggers cheer(): RS.settings.cheer_reward_title, or
## CHEER_REWARD_TITLE ("Cheer!") when that is empty.
func cheer_reward_title() -> String:
	var title: String = RS.settings.cheer_reward_title if RS.settings else ""
	return title if not title.is_empty() else CHEER_REWARD_TITLE


func is_cheer_running() -> bool:
	return _cheer_active


func is_cheer_queued() -> bool:
	return _cheer_queued


## Length of the applause in seconds, or CHEER_FALLBACK_SECONDS without it.
func cheer_audio_seconds() -> float:
	_cheer_load_assets()
	if _cheer_sfx:
		var length := _cheer_sfx.get_length()
		if length > 0.0:
			return length
	return CHEER_FALLBACK_SECONDS


## "Cheer!" channel-point reward: applause plus five cheerleaders at the bottom
## of the screen for as long as the applause lasts. A redemption while a run is
## playing is queued (at most one) and starts when the current run has finished;
## any further redemption is dropped. The running sound is never cut off.
func cheer() -> void:
	if _cheer_active:
		if _cheer_queued:
			cheer_dropped += 1
			_log.i("Cheer: dropped, one run is playing and one is already queued")
			return
		_cheer_queued = true
		_log.i("Cheer: queued after the current run")
		return
	_cheer_active = true
	var again := true
	while again:
		await _cheer_run()
		again = _cheer_queued
		_cheer_queued = false
	_cheer_active = false


## One run: a CanvasLayer (group CHEER_GROUP, layer CHEER_LAYER) holding the
## sprites and the applause player, freed at the end. Sprites are Node2Ds, not
## Controls, and nothing joins the "UI" group, so the layer stays click-through.
func _cheer_run() -> void:
	_cheer_load_assets()
	if _cheer_textures.is_empty() and _cheer_sfx == null:
		_log.e("Cheer: no assets could be loaded from %s, skipping" % CHEER_DIR)
		return
	cheer_plays += 1
	var duration := cheer_seconds_override if cheer_seconds_override > 0.0 else cheer_audio_seconds()

	var layer := CanvasLayer.new()
	layer.name = "CheerLayer"
	layer.layer = CHEER_LAYER
	layer.add_to_group(CHEER_GROUP)
	add_child(layer)

	# Lay the girls out in original-composition pixels (bottom-aligned, x from
	# layout.json), then scale the group down if the viewport is too small and
	# center it horizontally with its origin on the bottom edge.
	var group_w := 0.0
	var group_h := 0.0
	for i in _cheer_textures.size():
		var size := _cheer_textures[i].get_size() * CHEER_SPRITE_SCALE
		group_w = maxf(group_w, _cheer_x[i] + size.x)
		group_h = maxf(group_h, size.y)
	var vp := get_viewport().get_visible_rect().size
	var fit := 1.0
	if group_w > 0.0 and vp.x > 0.0:
		fit = minf(fit, vp.x / group_w)
	if group_h > 0.0 and vp.y > 0.0:
		fit = minf(fit, vp.y / (group_h + CHEER_BOUNCE_MAX))
	var group := Node2D.new()
	group.name = "Girls"
	group.scale = Vector2(fit, fit)
	group.position = Vector2((vp.x - group_w * fit) / 2.0, vp.y)
	layer.add_child(group)

	# Hidden = fully below the bottom edge, even at the top of a bounce.
	var hidden_y := group_h + CHEER_BOUNCE_MAX + 4.0
	var holders: Array[Node2D] = []
	var rises: Array[Tween] = []
	for i in _cheer_textures.size():
		var tex := _cheer_textures[i]
		# The holder does the rise and the drop; the sprite inside it bounces.
		var holder := Node2D.new()
		holder.position = Vector2(_cheer_x[i], hidden_y)
		group.add_child(holder)
		var spr := Sprite2D.new()
		spr.name = "girl_%d" % (i + 1)
		spr.texture = tex
		spr.centered = false
		spr.scale = Vector2(CHEER_SPRITE_SCALE, CHEER_SPRITE_SCALE)
		spr.offset = Vector2(0.0, -tex.get_height()) # feet on the holder's origin
		holder.add_child(spr)
		holders.append(holder)

		var rise := holder.create_tween()
		rise.tween_interval(randf_range(0.0, CHEER_STAGGER))
		rise.tween_property(holder, "position:y", 0.0, CHEER_RISE) \
			.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		rises.append(rise)

		# Independent bounce: |sin| hops with a random height, period and phase.
		var height := randf_range(CHEER_BOUNCE_MIN, CHEER_BOUNCE_MAX)
		var phase := randf_range(0.0, PI)
		var bounce := spr.create_tween().set_loops()
		bounce.tween_method(func(t: float) -> void: spr.position.y = -height * absf(sin(t)),
			phase, phase + PI, randf_range(CHEER_BOUNCE_PERIOD_MIN, CHEER_BOUNCE_PERIOD_MAX))

	var player := AudioStreamPlayer.new()
	player.name = "sfx_cheer"
	player.stream = _cheer_sfx
	layer.add_child(player)
	if _cheer_sfx:
		player.play()
	_log.i("Cheer: run %d (%.2f s, %d sprites)" % [cheer_plays, duration, holders.size()])

	await get_tree().create_timer(duration).timeout
	if not is_instance_valid(layer):
		return
	for tw in rises:
		if tw.is_valid():
			tw.kill()
	for holder in holders:
		var drop := holder.create_tween()
		drop.tween_interval(randf_range(0.0, CHEER_STAGGER))
		drop.tween_property(holder, "position:y", hidden_y, CHEER_DROP) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	await get_tree().create_timer(CHEER_DROP + CHEER_STAGGER + 0.05).timeout
	if is_instance_valid(layer):
		player.stop()
		layer.queue_free()


## Loads the sprites, their x positions and the applause. Missing assets are
## logged and skipped; a later call retries until everything has loaded.
func _cheer_load_assets() -> void:
	if _cheer_loaded:
		return
	var xs := _cheer_layout_x()
	_cheer_textures.clear()
	_cheer_x.clear()
	for i in CHEER_GIRL_FILES.size():
		var tex := _cheer_load_texture(CHEER_DIR + CHEER_GIRL_FILES[i])
		if tex:
			_cheer_textures.append(tex)
			_cheer_x.append(xs[i])
	if _cheer_sfx == null:
		_cheer_sfx = _cheer_load_sfx(CHEER_SFX)
	_cheer_loaded = _cheer_textures.size() == CHEER_GIRL_FILES.size() and _cheer_sfx != null


## Left x of each girl from layout.json (crop_xyxy[0]), else CHEER_FALLBACK_X.
func _cheer_layout_x() -> Array[float]:
	var out: Array[float] = []
	for x in CHEER_FALLBACK_X:
		out.append(float(x))
	if not FileAccess.file_exists(CHEER_LAYOUT):
		_log.w("Cheer: %s not found, using the built-in layout" % CHEER_LAYOUT)
		return out
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(CHEER_LAYOUT)) != OK \
			or not json.data is Dictionary or not json.data.get("girls") is Array:
		_log.w("Cheer: %s is not valid, using the built-in layout" % CHEER_LAYOUT)
		return out
	for girl in json.data["girls"]:
		if not girl is Dictionary:
			continue
		var idx := CHEER_GIRL_FILES.find(str(girl.get("filename", "")))
		var crop = girl.get("crop_xyxy")
		if idx >= 0 and crop is Array and not crop.is_empty() and (crop[0] is float or crop[0] is int):
			out[idx] = float(crop[0])
	return out


## The imported texture when Godot has imported it; otherwise (a checkout whose
## .godot cache predates these files) the PNG is decoded directly.
func _cheer_load_texture(path: String) -> Texture2D:
	if ResourceLoader.exists(path):
		var tex := ResourceLoader.load(path) as Texture2D
		if tex:
			return tex
	if FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		if img and not img.is_empty():
			return ImageTexture.create_from_image(img)
	_log.e("Cheer: could not load %s" % path)
	return null


## Same fallback as _cheer_load_texture, for the MP3.
func _cheer_load_sfx(path: String) -> AudioStream:
	if ResourceLoader.exists(path):
		var snd := ResourceLoader.load(path) as AudioStream
		if snd:
			return snd
	if FileAccess.file_exists(path):
		var bytes := FileAccess.get_file_as_bytes(path)
		if not bytes.is_empty():
			var mp3 := AudioStreamMP3.new()
			mp3.data = bytes
			if mp3.get_length() > 0.0:
				return mp3
	_log.e("Cheer: could not load %s" % path)
	return null
#endregion


#region Slots (nivek relay kind "slots")
func is_slots_running() -> bool:
	return is_instance_valid(_slots_layer) and not _slots_layer.is_queued_for_deletion()


func is_slots_queued() -> bool:
	return not _slots_pending.is_empty()


## spin_id of the spin waiting for the current run to finish, or "".
func slots_pending_spin_id() -> String:
	return str(_slots_pending.get("spin_id", ""))


## Length of one run in seconds (before slots_seconds_scale).
func slots_run_seconds(win: bool) -> float:
	if win:
		return SLOTS_REVEAL + SLOTS_WIN_FLASH + SLOTS_WIN_HOLD + SLOTS_OUT
	return SLOTS_REVEAL + SLOTS_LOSE_DIM + SLOTS_LOSE_HOLD + SLOTS_OUT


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
## slots_result / slots_symbols / slots_spin_id) holding the panel. Every tween
## belongs to a node under the layer, so freeing the layer (or the whole scene)
## stops everything; the last tween step frees the layer and starts the pending
## spin. All Controls ignore the mouse and none joins "UI", so it's click-through.
## Sounds (sfx_slots_spin, sfx_slots_win) and the win-only back-light and
## sparkles (slots_glow, slots_sparkles) live under the same layer.
func _slots_start(data: Dictionary) -> void:
	slots_runs += 1
	_slots_load_sfx()
	var k := slots_seconds_scale if slots_seconds_scale > 0.0 else 1.0
	var spin_id: String = data["spin_id"]
	var result: String = data["result"]
	var win := result == "win"
	var symbols: PackedStringArray = data["symbols"]
	var who := slots_clean_text(str(data["user_name"]))
	if who.is_empty():
		who = slots_clean_text(str(data["user_login"]))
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
	layer.add_child(root)

	# Win only: back-light (drawn behind the panel) and sparkles (over it), both
	# children of the panel so they slide, scale and fade with it. Invisible /
	# not emitting until the reveal (_slots_win_fx).
	var backlight: TextureRect = null
	var sparkles: CPUParticles2D = null
	if win:
		backlight = _slots_backlight()
		root.add_child(backlight)
		sparkles = _slots_sparkles()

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
	glow_style.border_color = SLOTS_GOLD
	glow.add_theme_stylebox_override("panel", glow_style)

	var reels := Control.new()
	reels.name = "reels"
	reels.mouse_filter = Control.MOUSE_FILTER_IGNORE
	var reels_w := 3.0 * SLOTS_REEL_SIZE.x + 2.0 * SLOTS_REEL_GAP
	reels.position = Vector2((SLOTS_SIZE.x - reels_w) / 2.0, SLOTS_REELS_Y)
	reels.size = Vector2(reels_w, SLOTS_REEL_SIZE.y)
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
	if sparkles:
		root.add_child(sparkles) # over everything

	# One player per sound, owned by the layer: _slots_finish stops them and
	# freeing the layer (end of run, or from outside) stops and frees them too.
	# Default bus at 0 dB, like the Cheer! applause (no volume setting exists).
	var sfx_spin := _slots_player("sfx_slots_spin", _slots_spin_sfx)
	layer.add_child(sfx_spin)
	var sfx_win: AudioStreamPlayer = null
	if win:
		sfx_win = _slots_player("sfx_slots_win", _slots_win_sfx)
		layer.add_child(sfx_win)
	# The reels start now; the clunks baked into spin.ogg match SLOTS_REEL_STOPS
	# at k = 1 (the sound is not stretched when tests shorten the timeline).
	slots_spin_sfx_plays += 1
	if sfx_spin.stream:
		sfx_spin.play()

	var tw := layer.create_tween()
	tw.tween_property(root, "position:x", x_shown, SLOTS_IN * k) \
		.set_trans(Tween.TRANS_CUBIC).set_ease(Tween.EASE_OUT)
	tw.parallel().tween_property(root, "modulate:a", 1.0, SLOTS_IN * k)
	tw.tween_interval((SLOTS_REVEAL - SLOTS_IN) * k)
	if win:
		tw.tween_callback(_slots_reveal.bind(lb_name, lb_amount, "%s won!" % who,
			slots_amount_text(payout, unit), SLOTS_GOLD))
		tw.tween_callback(_slots_win_fx.bind(sfx_spin, sfx_win, sparkles))
		# Three pulses: gold border, back-light and reels up, then back down.
		var step := SLOTS_WIN_FLASH / 6.0 * k
		for p in 3:
			tw.tween_property(glow, "modulate:a", 1.0, step)
			tw.parallel().tween_property(reels, "modulate", Color(1.5, 1.4, 0.9), step)
			tw.parallel().tween_property(backlight, "modulate:a", 1.0, step)
			if p == 0:
				tw.parallel().tween_property(lb_amount, "modulate:a", 1.0, step)
			tw.tween_property(glow, "modulate:a", 0.35, step)
			tw.parallel().tween_property(reels, "modulate", Color.WHITE, step)
			tw.parallel().tween_property(backlight, "modulate:a", 0.6, step)
		# Hold: the back-light breathes twice (same total length as before).
		var breath := SLOTS_WIN_HOLD / 4.0 * k
		for _b in 2:
			tw.tween_property(backlight, "modulate:a", 0.9, breath) \
				.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
			tw.tween_property(backlight, "modulate:a", 0.6, breath) \
				.set_trans(Tween.TRANS_SINE).set_ease(Tween.EASE_IN_OUT)
		# No new sparkles during the fade-out; live ones fade with the panel and
		# are freed with the layer.
		tw.tween_callback(sparkles.set.bind(&"emitting", false))
	else:
		var lost := "-%d %s" % [bet, unit] if bet > 0 else ""
		tw.tween_callback(_slots_reveal.bind(lb_name, lb_amount, who, lost, Color(0.78, 0.78, 0.82)))
		tw.tween_property(reels, "modulate", Color(0.55, 0.55, 0.6), SLOTS_LOSE_DIM * k)
		tw.parallel().tween_property(lb_amount, "modulate:a", 0.85, SLOTS_LOSE_DIM * k)
		tw.tween_interval(SLOTS_LOSE_HOLD * k)
	tw.tween_property(root, "modulate:a", 0.0, SLOTS_OUT * k)
	tw.tween_callback(_slots_finish.bind(layer))
	_log.i("Slots: run %d, spin %s: %s %s (bet %d, payout %d)" % [
		slots_runs, spin_id, who, result, bet, payout])


## Win flourish text for the payload's gross `payout`, matching nivek's chat win
## line: "+200 coins" (bet 10, payout 200), "+0 coins", or "-5 coins" should an
## amount ever be negative.
static func slots_amount_text(amount: int, unit: String) -> String:
	if amount < 0:
		return "-%d %s" % [-amount, unit]
	return "+%d %s" % [amount, unit]


## How far the win back-light (SLOTS_GLOW_SPREAD times the panel, centred on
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


func _slots_reveal(lb_name: Label, lb_amount: Label, name_text: String, amount_text: String, color: Color) -> void:
	lb_name.text = name_text
	lb_amount.text = amount_text
	lb_amount.add_theme_color_override("font_color", color)


## Win reveal (tween callback, after _slots_reveal): the reel-stop clunks are
## over by now and only the whir's decay is left, so the spin sound is cut to
## keep the jingle clean; then the jingle, and the sparkles start.
func _slots_win_fx(sfx_spin: AudioStreamPlayer, sfx_win: AudioStreamPlayer, sparkles: CPUParticles2D) -> void:
	sfx_spin.stop()
	slots_win_sfx_plays += 1
	if sfx_win.stream:
		sfx_win.play()
	sparkles.emitting = true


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


## Small centred label, outlined like the event alerts, click-through.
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
	if _slots_spin_sfx == null:
		_slots_spin_sfx = _slots_load_ogg(SLOTS_SFX_SPIN)
	if _slots_win_sfx == null:
		_slots_win_sfx = _slots_load_ogg(SLOTS_SFX_WIN)
	_slots_sfx_loaded = _slots_spin_sfx != null and _slots_win_sfx != null


## Same fallback as _cheer_load_sfx: the imported stream when Godot has imported
## the file, otherwise (a checkout whose .godot cache predates it) the Ogg file
## is decoded directly.
func _slots_load_ogg(path: String) -> AudioStream:
	if ResourceLoader.exists(path):
		var snd := ResourceLoader.load(path) as AudioStream
		if snd:
			return snd
	if FileAccess.file_exists(path):
		var bytes := FileAccess.get_file_as_bytes(path)
		if not bytes.is_empty():
			var ogg := AudioStreamOggVorbis.load_from_buffer(bytes)
			if ogg and ogg.get_length() > 0.0:
				return ogg
	_log.w("Slots: could not load %s, playing without it" % path)
	return null


## A stopped player for `stream` (may be null: then it never plays), at
## SLOTS_SFX_VOLUME_DB.
func _slots_player(node_name: String, stream: AudioStream) -> AudioStreamPlayer:
	var player := AudioStreamPlayer.new()
	player.name = node_name
	player.stream = stream
	player.volume_db = SLOTS_SFX_VOLUME_DB
	return player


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


## Win back-light "slots_glow": a warm radial glow SLOTS_GLOW_SPREAD times the
## panel size, centred on it and drawn behind it (show_behind_parent). Starts
## transparent; the win timeline pulses it. The panel is placed with
## slots_inset() so the whole glow stays on screen.
func _slots_backlight() -> TextureRect:
	var c := SLOTS_GLOW_COLOR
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
func _slots_sparkles() -> CPUParticles2D:
	var p := CPUParticles2D.new()
	p.name = "slots_sparkles"
	p.emitting = false
	p.amount = SLOTS_SPARKLE_AMOUNT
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


## One reel of the slots widget: a clipped dark cell that scrolls a strip of
## symbols downwards (`scroll` counts symbols; strip[i] is centred when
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
		# The centred symbol moves down as scroll grows; the next comes from above.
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

#"!tts" == "en_GB"
#"!tts_us" == "en_US"
#"!tts_it" == "it_IT"
#"!tts_es" == "es_ES"
#"!tts_fr" == "fr_FR"
#"!tts_de" == "de_DE"
#"!tts_pl" == "pl_PL"
#"!tts_ru" == "ru_RU"
##"!tts_dk" == "dk_DK"
##"!tts_ro" == "ro_RO"
##"!tts_aus" == "en_AS"

##(0)en_US: TTS_MS_EN-US_DAVID_11.0
##(1)en_GB: TTS_MS_EN-GB_HAZEL_11.0
##(2)de_DE: TTS_MS_DE-DE_HEDDA_11.0
##(3)en_US: TTS_MS_EN-US_ZIRA_11.0
##(4)es_ES: TTS_MS_ES-ES_HELENA_11.0
##(5)fr_FR: TTS_MS_FR-FR_HORTENSE_11.0
##(6)it_IT: TTS_MS_IT-IT_ELSA_11.0
##(7)pl_PL: TTS_MS_PL-PL_PAULINA_11.0
##(8)ru_RU: TTS_MS_RU-RU_IRINA_11.0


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
	DisplayServer.tts_speak(text, voice_id, 100, pitch, speed)
	#DisplayServer.tts_speak(text, voice_id, 100)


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
	
	RS.twitcher.chat("Manadono has snow in the overlay, check it out: twitch.tv/manadono")
	RS.manadono_snow.show()
	await get_tree().create_timer(10.0).timeout
	RS.manadono_snow.hide()
