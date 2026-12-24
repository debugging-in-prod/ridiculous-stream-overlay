extends RefCounted
class_name RSTwitchReward

## A channel-point reward in Twitch's own shape: what nivek's
## /api/overlay/twitch/rewards returns and what the rewards panel saves as JSON
## in the redeems folder. to_dict() writes the keys from_json() reads, so files
## saved by earlier versions keep loading.

const _TEXT_FIELDS: Array[StringName] = [&"broadcaster_id", &"broadcaster_login", &"broadcaster_name", &"id", &"title", &"prompt", &"background_color", &"cooldown_expires_at"]
const _INT_FIELDS: Array[StringName] = [&"cost", &"redemptions_redeemed_current_stream"]
const _BOOL_FIELDS: Array[StringName] = [&"is_enabled", &"is_user_input_required", &"is_paused", &"is_in_stock", &"should_redemptions_skip_request_queue"]
## Nested objects, kept as Twitch sends them ({} when missing or null; `image`
## is null for a reward without its own icon).
const _OBJECT_FIELDS: Array[StringName] = [&"image", &"default_image", &"max_per_stream_setting", &"max_per_user_per_stream_setting", &"global_cooldown_setting"]

var broadcaster_id: String = ""
var broadcaster_login: String = ""
var broadcaster_name: String = ""
var id: String = ""
var title: String = ""
var prompt: String = ""
var cost: int = 0
## {"url_1x", "url_2x", "url_4x"}
var image: Dictionary = {}
var default_image: Dictionary = {}
var background_color: String = ""
var is_enabled: bool = false
var is_user_input_required: bool = false
## {"is_enabled", "max_per_stream"}
var max_per_stream_setting: Dictionary = {}
## {"is_enabled", "max_per_user_per_stream"}
var max_per_user_per_stream_setting: Dictionary = {}
## {"is_enabled", "global_cooldown_seconds"}
var global_cooldown_setting: Dictionary = {}
var is_paused: bool = false
var is_in_stock: bool = false
var should_redemptions_skip_request_queue: bool = false
var redemptions_redeemed_current_stream: int = 0
var cooldown_expires_at: String = ""


## Missing, null or wrongly typed fields keep their defaults.
static func from_json(d: Dictionary) -> RSTwitchReward:
	var r := RSTwitchReward.new()
	for field: StringName in _TEXT_FIELDS:
		var v: Variant = d.get(String(field))
		if v is String:
			r.set(field, v)
	for field: StringName in _INT_FIELDS:
		var v: Variant = d.get(String(field))
		if v is float or v is int:
			r.set(field, int(v))
	for field: StringName in _BOOL_FIELDS:
		var v: Variant = d.get(String(field))
		if v is bool:
			r.set(field, v)
	for field: StringName in _OBJECT_FIELDS:
		var v: Variant = d.get(String(field))
		if v is Dictionary:
			r.set(field, (v as Dictionary).duplicate(true))
	return r


func to_dict() -> Dictionary:
	var out: Dictionary = {}
	for field: StringName in _TEXT_FIELDS + _INT_FIELDS + _BOOL_FIELDS:
		out[String(field)] = get(field)
	for field: StringName in _OBJECT_FIELDS:
		var v: Dictionary = get(field)
		if not v.is_empty():
			out[String(field)] = v.duplicate(true)
	return out


## The reward's own icon (largest size), "" if it has none.
func image_url() -> String:
	return str(image.get("url_4x", ""))
