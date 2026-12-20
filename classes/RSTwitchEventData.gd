extends RefCounted
class_name RSTwitchEventData

var type: String

var user_id: int
var username: String     # from twitch API username is "user_login"
var display_name: String # from twitch API display_name is "user_name"
var followed_at: String
var from_broadcaster_user_id: int
var from_broadcaster_username: String     # from twitch API username is "user_login"
var from_broadcaster_display_name: String # from twitch API display_name is "user_name"
var viewers: int
var user_input: String
var status: String
var reward_id: String
var reward_title: String
var reward_cost: int
var reward_prompt: String
var is_anonymous: bool
var message: String
var bits: int
var tier: int
var is_gift: bool
# channel.subscription.gift (relay kind sub_gift): subs in this batch, and the
# gifter's all-time gift count in the channel (0 when Twitch hides it).
var total: int
var cumulative_total: int
# channel.subscription.message (relay kind resub): months subscribed in total,
# the shared streak (0 when not shared) and the length of the purchase just
# made (1 for a monthly renewal). The resub text goes in `message`.
var cumulative_months: int
var streak_months: int
var duration_months: int
var power_up_id: String
var power_up_title: String
var product_sku: String
# Set by RSNivekRelay for relay events (cheer, redemption, power_up,
# extension, follow, subscribe, sub_gift, resub, raid); empty/0 on
# the direct-Twitch path. relay_event_id is nivek's envelope `id`: for power_up
# (and cheer) the Twitch EventSub message id, for extension the Bits
# transaction id. One purchase = one id, so paid handlers dedupe on it
# (RSCustom.paid_seen; redemptions: RSCustom.redemption_seen; follow, sub and
# raid alerts: RSCustom.audience_seen). relay_seq is the
# per-broadcaster relay log seq.
var relay_event_id: String
var relay_seq: int
# Also set by RSNivekRelay, for live-only effects (RSCustom.turn_stream_off_stale_reason,
# RSCustom.redemption_stale_reason for channel-point reward effects,
# RSCustom.audience_stale_reason for follow, sub and raid alerts):
# relay_replay is true when the event came with the replayed backlog (before
# "ready", e.g. after a reconnect) or nivek flagged it replay/backfill;
# relay_ts is the unix time of its server timestamp `ts` and relay_newest_ts the
# newest server ts seen on the connection when it was delivered (-1.0 = none).
# Other effects ignore them, so their replay behaviour is unchanged.
var relay_replay: bool = false
var relay_ts: float = -1.0
var relay_newest_ts: float = -1.0
# When the event happened, as sent (RFC 3339 string, "" if absent): the
# payload's created_at, or redeemed_at for a channel-point redemption.
var created_at: String

## Fields a paid trigger keeps when it is saved to disk (RSPaidLedger pending
## items: a queued scare restored after a quit or crash).
const PERSIST_FIELDS: Array[String] = [
	"type", "user_id", "username", "display_name", "is_anonymous", "message", "bits",
	"power_up_id", "power_up_title", "product_sku",
	"relay_event_id", "relay_seq", "relay_ts", "relay_newest_ts", "created_at",
]


## PERSIST_FIELDS as a JSON-safe Dictionary.
func to_persist_dict() -> Dictionary:
	var out: Dictionary = {}
	for f: String in PERSIST_FIELDS:
		out[f] = get(f)
	return out


## Rebuilds an event from to_persist_dict(). Unknown keys are ignored; each
## known one is converted to its field's type (JSON numbers come back as
## floats); a value of the wrong kind leaves the field at its default. Marked
## relay_replay: it is delivered again, not live.
static func from_persist_dict(d: Dictionary) -> RSTwitchEventData:
	var data := RSTwitchEventData.new()
	for f: String in PERSIST_FIELDS:
		if not d.has(f):
			continue
		var v: Variant = d[f]
		match typeof(data.get(f)):
			TYPE_INT:
				if v is int or v is float:
					data.set(f, int(v))
			TYPE_FLOAT:
				if v is int or v is float:
					data.set(f, float(v))
			TYPE_BOOL:
				if v is bool:
					data.set(f, v)
			TYPE_STRING:
				if v is String:
					data.set(f, v)
	data.relay_replay = true
	return data


static func create_from_event_body(_type: String, body: Dictionary) -> RSTwitchEventData:
	var data := RSTwitchEventData.new()
	data.type = _type
	if body.has("user_id"): data.user_id = body.user_id as int
	if body.has("user_login"): data.username = body.user_login
	if body.has("user_name"): data.display_name = body.user_name
	if body.get("created_at") is String: data.created_at = body.created_at
	match _type:
		"channel.follow":
			if body.get("followed_at") is String: data.followed_at = body.followed_at
		"channel.channel_points_custom_reward_redemption.add":
			# The raw Twitch body (RSTwitcher), or the same shape rebuilt from
			# the nivek relay's flat payload (RSNivekRelay.redemption_event_body).
			data.user_input = body.user_input
			if body.reward.get("id") is String: data.reward_id = body.reward.id
			data.status = body.status
			data.reward_title = body.reward.title
			data.reward_cost = body.reward.cost as int
			data.reward_prompt = body.reward.prompt
			if body.get("redeemed_at") is String: data.created_at = body.redeemed_at
		"channel.raid":
			data.from_broadcaster_user_id = body.from_broadcaster_user_id as int
			data.from_broadcaster_username = body.from_broadcaster_user_login
			data.from_broadcaster_display_name = body.from_broadcaster_user_name
			data.viewers = body.viewers as int
		"channel.cheer":
			data.is_anonymous = body.is_anonymous
			data.message = body.message
			data.bits = body.bits as int
		"channel.custom_power_up_redemption.add":
			# Fed from the nivek relay's flat PowerUpPayload, not a raw Twitch body.
			data.power_up_id = body.get("power_up_id", "")
			data.power_up_title = body.get("power_up_title", "")
			data.bits = int(body.get("bits", 0))
		"extension.bits":
			# Fed from the nivek relay's flat ExtensionPayload. Dispatch on
			# product_sku, the analogue of power_up_title / reward_title.
			data.product_sku = body.get("product_sku", "")
			data.bits = int(body.get("bits", 0))
		"channel.subscribe":
			data.tier = body.tier as int
			data.is_gift = body.is_gift
		"channel.subscription.gift":
			# Not on the direct-Twitch path (RSTwitcher doesn't route it); fed
			# from the nivek relay's SubGiftPayload rebuilt as the Twitch body
			# (RSNivekRelay.audience_event_body). Every field is optional here.
			var anon: Variant = body.get("is_anonymous")
			data.is_anonymous = anon is bool and anon
			data.tier = _int_field(body, "tier")
			data.total = _int_field(body, "total")
			data.cumulative_total = _int_field(body, "cumulative_total")
		"channel.subscription.message":
			# Same: relay-only (ResubPayload). Twitch's body has message as an
			# object {text, emotes}; a plain string is read too.
			data.tier = _int_field(body, "tier")
			var msg: Variant = body.get("message")
			if msg is Dictionary and (msg as Dictionary).get("text") is String:
				data.message = (msg as Dictionary)["text"]
			elif msg is String:
				data.message = msg
			data.cumulative_months = _int_field(body, "cumulative_months")
			data.streak_months = _int_field(body, "streak_months")
			data.duration_months = _int_field(body, "duration_months")
	return data


# body[key] as an int: a number (truncated) or an integer string, else 0.
static func _int_field(body: Dictionary, key: String) -> int:
	var v: Variant = body.get(key)
	if v is int:
		return v
	if v is float and is_finite(v):
		return int(v)
	if v is String and (v as String).strip_edges().is_valid_int():
		return int((v as String).strip_edges())
	return 0
