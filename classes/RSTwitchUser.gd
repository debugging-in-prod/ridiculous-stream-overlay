extends RefCounted
class_name RSTwitchUser

## A Twitch account as nivek's /api/overlay/twitch/user returns it. The user
## list entry kept on disk is RSUser.

var id: String = ""
var login: String = ""
var display_name: String = ""
var type: String = ""
var broadcaster_type: String = ""
var description: String = ""
var profile_image_url: String = ""
var offline_image_url: String = ""
var created_at: String = ""


## Missing or null fields keep their defaults.
static func from_json(d: Dictionary) -> RSTwitchUser:
	var u := RSTwitchUser.new()
	u.id = RSTwitchApi.id_text(d.get("id"))
	for field: StringName in [&"login", &"display_name", &"type", &"broadcaster_type", &"description", &"profile_image_url", &"offline_image_url", &"created_at"]:
		var v: Variant = d.get(String(field))
		if v is String:
			u.set(field, v)
	return u
