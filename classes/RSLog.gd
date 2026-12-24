@tool
extends RefCounted
class_name RSLog

## Named, coloured console logger that can be switched per name in the project
## settings: ridiculous_stream/logs/<name> = "off" (default) | "info" | "debug".
## i / w / e print on "info" and "debug", d only on "debug". Never pass a token,
## secret or request body to it.

const SETTING_PREFIX := "ridiculous_stream/logs/"

## Name shown in every line.
var context_name: String
var suffix: String = ""
var enabled: bool
var debug: bool
var color: String


func _init(ctx_name: String, active: bool = false, should_debug: bool = false) -> void:
	context_name = ctx_name
	color = _color_for(ctx_name)
	var level: String = str(ProjectSettings.get_setting(SETTING_PREFIX + ctx_name, "off"))
	enabled = active or level in ["info", "debug"]
	debug = should_debug or level == "debug"


func is_enabled() -> bool:
	return enabled


func set_enabled(status: bool) -> void:
	enabled = status


func set_suffix(s: String) -> void:
	suffix = "-" + s


## Info.
func i(text: String) -> void:
	if enabled:
		_print("I", text)


## Warning.
func w(text: String) -> void:
	if enabled:
		_print("W", text, "[i]", "[/i]")


## Error.
func e(text: String) -> void:
	if enabled:
		_print("E", text, "[b]", "[/b]")


## Debug.
func d(text: String) -> void:
	if enabled and debug:
		_print("D", text, "[i]", "[/i]")


func _print(level: String, text: String, open: String = "", close: String = "") -> void:
	print_rich("%s %s%s[color=%s][%s%s] %s[/color]%s" % [Time.get_ticks_msec(), level, open, color, context_name, suffix, text, close])


# A stable, slightly brightened colour per name.
static func _color_for(text: String) -> String:
	var h: int = text.hash()
	var out := "#"
	for shift: int in [0, 8, 16]:
		out += "%02x" % mini(int(((h >> shift) & 0xFF) * 1.5), 255)
	return out
