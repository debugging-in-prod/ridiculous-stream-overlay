extends RefCounted
class_name RSCommandInfo

## Who sent a chat command and with which arguments (nivek `command` frame,
## RSCustom.on_relay_command). Passed to every command handler.

## The command's name as nivek sent it, without the "!".
var command: String = ""
## Login of the chatter.
var username: String = ""
var display_name: String = ""
## Twitch user id, "" if the frame had none.
var user_id: String = ""
var arguments: Array[String] = []


func _init(p_command: String = "", p_username: String = "", p_user_id: String = "", p_arguments: Array[String] = [], p_display_name: String = "") -> void:
	command = p_command
	username = p_username
	user_id = p_user_id
	arguments = p_arguments
	display_name = p_display_name if not p_display_name.is_empty() else p_username
