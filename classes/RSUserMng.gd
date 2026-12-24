extends Node
class_name RSUserMng

static var _log: RSLog = RSLog.new(&"RSUserMng")

## FILENAMES json
## file tamplate -> {user_id}_{username}.json

var folder: String:
	get(): return RSSettings.get_users_path()

var known: Dictionary[int, RSUser] = {} # {user_id (int): user_object (RSUser)}
# TODO: populate unknown users
var unknown: Dictionary[int, RSUser] = {} # {user_id (int): user_object (RSUser)} CACHE
var username_to_user_id: Dictionary[String, int] = {} # -> {username (String): user_id (int)} # used for known and cached unknown
var live_streamers_data: Dictionary[int, RSTwitchStream] = {} #user-ids

signal user_added(user: RSUser)
signal user_updated(user: RSUser)
signal user_deleted(user: RSUser)
signal known_users_updated
signal live_streamers_updating
signal live_streamers_updated


#region INIT
func start():
	_log.i("Started")
	known = load_all_users_from_folder(folder)
	username_to_user_id = {}
	for user_id: int in known:
		var user: RSUser = known[user_id]
		username_to_user_id[user.username] = user_id
	known_users_updated.emit()


#endregion


#region LOAD/SAVE/DELETE
func save_user(user: RSUser) -> void:
	if not user:
		_log.e("RSUserMng: Trying to save user null")
		return
	save_user_to_json(user, folder)
	
	var user_is_new: bool = not is_user_id_known(user.user_id)
	known[user.user_id] = user
	username_to_user_id[user.username] = user.user_id
	if user_is_new: user_added.emit(user)
	else: user_updated.emit(user)
	known_users_updated.emit()


func save_all() -> void:
	_log.i("Saving all users")
	save_all_users_to_folder(known, folder)


func delete_user(user: RSUser) -> void:
	if not user:
		push_warning("RSUserMng: attempt to delete null User")
		return
	var filename: String = get_filename_from_user_id(user.user_id, folder)
	while not filename.is_empty():
		OS.move_to_trash(folder + filename)
		filename = get_filename_from_user_id(user.user_id, folder)
	
	if known.has(user.user_id):
		known.erase(user.user_id)
	if username_to_user_id.has(user.username):
		username_to_user_id.erase(user.username)
	user_deleted.emit(user)
	known_users_updated.emit()
#endregion


#region TWITCH
func refresh_live_streamers() -> void:
	live_streamers_updating.emit()
	live_streamers_data = await RS.twitch_api.get_live_streamers_data()
	live_streamers_updated.emit()
#endregion


#region USER UTILITIES
## null when the user is not in the user list.
func get_known_user_from_user_id(user_id: int) -> RSUser:
	if !is_user_id_known(user_id):
		return
	return known[user_id]


## null when the user is not in the user list.
func get_known_user_from_username(username: String) -> RSUser:
	if !is_username_known(username):
		return
	var user_id = username_to_user_id[username]
	return known[user_id]


## null when the user is not in the user list and the lookup failed (no device
## token, nivek unreachable or signed out, no such account).
func get_any_user_from_username(username: String) -> RSUser:
	var user: RSUser
	var user_id: int = 0
	if username in username_to_user_id.keys():
		user_id = username_to_user_id[username]
		user = await get_any_user_from_user_id(user_id)
	else:
		user = await user_from_twitch_api(username)
	return user
	

## null like get_any_user_from_username.
func get_any_user_from_user_id(user_id: int) -> RSUser:
	var user: RSUser
	if known.has(user_id):
		user = known[user_id]
	elif unknown.has(user_id):
		user = unknown[user_id]
	else:
		user = await user_from_twitch_api("", user_id)
	return user


## The account as Twitch has it now (not remembered), null when it doesn't exist
## or the lookup failed.
func get_t_user_from_twitch_api(user_id: int) -> RSTwitchUser:
	var res: RSTwitchApi.Result = await RS.twitch_api.request_user(str(user_id))
	return RSTwitchUser.from_json(res.data) if res.ok else null


## null when there is no such account or the lookup failed.
func user_from_twitch_api(username: String = "", user_id: int = 0) -> RSUser:
	var t_user: RSTwitchUser
	if !username.is_empty():
		t_user = await RS.twitch_api.get_user(username)
	elif user_id != 0:
		t_user = await RS.twitch_api.get_user_by_id(str(user_id))
	if not t_user:
		return null
	
	var user: RSUser = RSUser.from_twitch_user(t_user)
	user.twitch_chat_color = await RS.twitch_api.get_user_color(user.user_id)
	return user


func get_known_streamers() -> Dictionary[int, RSUser]:
	var results: Dictionary[int, RSUser] = {}
	for user_id: int in known.keys():
		if known[user_id].is_streamer:
			results[user_id] = known[user_id]
	return results


func is_user_known(user: RSUser) -> bool:
	return known.has(user.user_id)


func is_username_known(username: String) -> bool:
	if username_to_user_id.has(username):
		var user_id = username_to_user_id[username]
		return is_user_id_known(user_id)
	return false


func is_user_id_known(user_id: int) -> bool:
	return known.has(user_id)


## Remembers the name colour a known user chats with (`color` as nivek's
## `command` frame has it: "#RRGGBB", or "" when the user never picked one).
func note_chat_color(user_id: int, color: String) -> void:
	if not color.is_valid_html_color() or not is_user_id_known(user_id):
		return
	var user: RSUser = known[user_id]
	if user.twitch_chat_color != Color(color):
		user.twitch_chat_color = Color(color)
		save_user_to_json(user, folder)
#endregion


#region CONNECTED METHODS
# !add_me (RSCustom.on_relay_command)
func _on_user_request_add(
			_from_username: String = "",
			info: RSCommandInfo = null,
			_args: PackedStringArray = []
		) -> void:
	var user_id: int = int(info.user_id)
	var user: RSUser
	if is_user_id_known(user_id):
		user = get_known_user_from_user_id(user_id)
		RS.twitch_api.chat("You are in %s! You are already in..." % user.display_name)
		return
	elif unknown.has(user_id):
		user = unknown[user_id]
	else:
		user = await get_any_user_from_user_id(user_id)
	if not user:
		# Not found, or the lookup failed (RSTwitchApi logged why).
		_log.w("User %s with user_id %d not added: no account data" % [info.username, user_id])
		return
	RS.twitch_api.chat("Welcome in %s Ridiculous Streaming!" % user.display_name)
	save_user(user)
#endregion


#region STATIC METHODS
static func load_all_users_from_folder(user_folder: String) -> Dictionary[int, RSUser]:
	var dic: Dictionary[int, RSUser] = {}
	var user_files = RSUtl.list_file_in_folder(user_folder, ["json"])
	for user_file in user_files:
		var abs_path = user_folder + user_file
		var user_dic: Dictionary = RSUtl.load_json(abs_path)
		var user: RSUser = RSUser.from_json(user_dic)
		dic[user.user_id] = user
	return dic


static func save_all_users_to_folder(users_dic: Dictionary, user_folder: String) -> void:
	for user: RSUser in users_dic.values():
		save_user_to_json(user, user_folder)

static func load_user_from_json(path: String) -> RSUser:
	if !FileAccess.file_exists(path):
		_log.e("Cannot find file: %s" % path)
		return null
	var user_dic: Dictionary = RSUtl.load_json(path)
	var user := RSUser.from_json(user_dic)
	return user
static func save_user_to_json(user: RSUser, user_folder: String) -> void:
	if user.username == "":
		_log.e("Save user to json: cannot save an user without a username")
		return
	var abs_path = user_folder + user_filename_json_from_user(user)
	var dict = user.to_dict()
	if not dict.is_empty():
		RSUtl.save_to_json(abs_path, dict)
	else:
		_log.e("Failed to save user. Missing data.")
static func get_filename_from_user_id(user_id: int, user_folder: String = "") -> String:
	var dir := DirAccess.open(user_folder)
	for filename in dir.get_files():
		var file_user_id: int = user_id_from_filename(filename)
		if file_user_id == user_id:
			return filename
	return ""

static func user_filename_basename_from_user(user: RSUser) -> String:
	var dic: Dictionary = {"user_id": user.user_id, "username": user.username}
	return "{user_id}_{username}".format(dic)
static func user_filename_json_from_user(user: RSUser) -> String:
	return user_filename_basename_from_user(user) + ".json"
static func username_from_filename(user_filename: String) -> String:
	var no_extension = user_filename.get_file().get_basename()
	return no_extension.split("_", false, 1)[1]
static func user_id_from_filename(user_filename: String) -> int:
	var no_extension = user_filename.get_file().get_basename()
	return int(no_extension.split("_", false, 1)[0])
#endregion
