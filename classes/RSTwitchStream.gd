extends RefCounted
class_name RSTwitchStream

## One live stream as nivek's /api/overlay/twitch/streams returns it.

var id: String = ""
var user_id: String = ""
var user_login: String = ""
var user_name: String = ""
var game_id: String = ""
var game_name: String = ""
var type: String = ""
var title: String = ""
var viewer_count: int = 0
var started_at: String = ""
var language: String = ""
## Holds the literal {width} and {height} placeholders.
var thumbnail_url: String = ""


## Missing or null fields keep their defaults.
static func from_json(d: Dictionary) -> RSTwitchStream:
	var s := RSTwitchStream.new()
	for field: StringName in [&"id", &"user_id", &"game_id"]:
		s.set(field, RSTwitchApi.id_text(d.get(String(field))))
	for field: StringName in [&"user_login", &"user_name", &"game_name", &"type", &"title", &"started_at", &"language", &"thumbnail_url"]:
		var v: Variant = d.get(String(field))
		if v is String:
			s.set(field, v)
	var viewers: Variant = d.get("viewer_count")
	if viewers is float or viewers is int:
		s.viewer_count = int(viewers)
	return s
