extends Node
class_name RSSummaryMng

var current_summary_file_path: String:
	get(): return RSSettings.get_summaries_path().path_join("stream_summary.json")
var stored_summary_file_path: String:
	get(): return RSSettings.get_summaries_path().path_join("stream_summary_%s.json")

var _tmr_autosave: Timer
var summary: RSSummary

static var _log: TwitchLogger = TwitchLogger.new(&"RSSummaryMng")

var real_commands_list: Array[String]

signal user_interactions_updated(user_id: int)


#region Init
func _ready() -> void:
	_tmr_autosave = Timer.new()
	_tmr_autosave.wait_time = 180
	_tmr_autosave.one_shot = false
	_tmr_autosave.timeout.connect(save_current_summary)
	add_child(_tmr_autosave)


func start() -> void:
	_log.enabled = true
	_log.i("Starting...")
	load_summary()
	connect_twitcher_events()
	_tmr_autosave.start()


func connect_twitcher_events() -> void:
	RS.twitcher.received_chat_message.connect(_on_received_chat_message)
	# Channel-point redemptions follow the same source rule as cheers, so the
	# redeem counts track whichever source is delivering them.
	RS.redemption_source().channel_points_redeemed.connect(_on_channel_points_redeemed)
	# Cheers come from the nivek relay when configured, else direct from Twitch,
	# so bit totals track whichever source is actually delivering cheers.
	RS.cheer_source().cheered.connect(_on_cheered)
	# Raids and subs through RSMain's router (RS.audience_source(kind) per
	# kind), so the counts track whichever source owns each kind and nothing
	# is counted twice.
	RS.audience_raided.connect(_on_raided)
	RS.audience_subscribed.connect(_on_subscribed)
#endregion


#region Events
func _on_received_chat_message(t_message: TwitchChatMessage) -> void:
	var user_id: int = int(t_message.chatter_user_id)
	if !RS.user_mng.is_user_id_known(user_id):
		return
	_add_interaction_from_chat(t_message)


## Relay redemptions not counted again because their envelope id was already
## counted in this summary (read by the smoke test).
var redemption_duplicates: int = 0


# Counts every redemption once, including a relay one RSCustom skipped as
# replayed or stale (it is a real redemption, just not live). A relay
# redemption whose id this summary already counted (nivek re-sending it, or
# re-delivering it after a crash) is not counted again: the ids live in the
# summary (RSSummary.counted_redemptions), saved with its counts, like cheers.
# Redemptions without an id (the direct-Twitch path) always count.
func _on_channel_points_redeemed(event_data: RSTwitchEventData) -> void:
	if event_data.type != "channel.channel_points_custom_reward_redemption.add":
		return
	if summary == null:
		return
	if summary.counted_redemptions.check_and_record(event_data.relay_event_id):
		redemption_duplicates += 1
		_log.i("Redemption id %s (seq %d) already counted in this summary, skipped" % [event_data.relay_event_id, event_data.relay_seq])
		return
	var user_id: int = int(event_data.user_id)
	if not RS.user_mng.is_user_id_known(user_id):
		return
	
	_init_interaction(user_id)
	var inter: RSUser.Interactions = summary.user_interactions[user_id]
	inter.channel_points_spent_count += event_data.reward_cost
	
	if inter.redeems.has(event_data.reward_title):
		inter.redeems[event_data.reward_title] += 1
	else:
		inter.redeems[event_data.reward_title] = 1
	user_interactions_updated.emit(user_id)


## Relay cheers not counted again because their envelope id was already counted
## in this summary (read by the smoke test).
var cheer_duplicates: int = 0


# A relay cheer whose id this summary already counted (nivek re-sending it, or
# re-delivering it after a crash) adds no bits. The ids live in the summary
# (RSSummary.counted_cheers) and are saved with its counts, so the check
# survives a restart exactly as far as the counts do. Cheers without an id (the
# direct-Twitch path, which drops repeated message ids itself) always count.
func _on_cheered(event_data: RSTwitchEventData) -> void:
	if event_data.type != "channel.cheer":
		return
	if summary == null:
		return
	if summary.counted_cheers.check_and_record(event_data.relay_event_id):
		cheer_duplicates += 1
		_log.i("Cheer id %s (seq %d) already counted in this summary, skipped" % [event_data.relay_event_id, event_data.relay_seq])
		return
	var user_id: int = int(event_data.user_id)
	if not RS.user_mng.is_user_id_known(user_id):
		return
	_init_interaction(user_id)
	var inter: RSUser.Interactions = summary.user_interactions[user_id]
	inter.bits_count += event_data.bits
	user_interactions_updated.emit(user_id)


## Relay raids and subs not counted again because their envelope id was already
## counted in this summary (read by the smoke test).
var audience_duplicates: int = 0


# Relay raids and subs count like redemptions: every one once, including one
# RSCustom skipped as flagged replay or stale (it is a real raid or sub, just
# not live; the pre-ready backlog is dropped earlier by RSMain's router); an id this summary already counted ("<kind>:<relay_event_id>" in
# RSSummary.counted_audience, saved with the counts) is not counted again.
# Events without an id (the direct-Twitch path) always count. Gifts: each
# recipient's subscribe (is_gift true) counts for the recipient, as on the
# Twitcher path; the gifter's sub_gift is never counted (it isn't bound here).
func _audience_already_counted(kind: String, event_data: RSTwitchEventData) -> bool:
	if event_data.relay_event_id.is_empty():
		return false
	if summary.counted_audience.check_and_record("%s:%s" % [kind, event_data.relay_event_id]):
		audience_duplicates += 1
		_log.i("Relay %s id %s (seq %d) already counted in this summary, skipped" % [kind, event_data.relay_event_id, event_data.relay_seq])
		return true
	return false


func _on_raided(event_data: RSTwitchEventData) -> void:
	if event_data.type != "channel.raid":
		return
	if summary == null:
		return
	if _audience_already_counted("raid", event_data):
		return
	var user_id: int = int(event_data.from_broadcaster_user_id)
	if not RS.user_mng.is_user_id_known(user_id):
		return
	_init_interaction(user_id)
	summary.user_interactions[user_id].raids_in_count += 1
	user_interactions_updated.emit(user_id)


func _on_subscribed(event_data: RSTwitchEventData) -> void:
	if event_data.type != "channel.subscribe":
		return
	if summary == null:
		return
	if _audience_already_counted("subscribe", event_data):
		return
	var user_id: int = int(event_data.user_id)
	if not RS.user_mng.is_user_id_known(user_id):
		return
	_init_interaction(user_id)
	var inter: RSUser.Interactions = summary.user_interactions[user_id]
	
	if inter.subscriptions.has(event_data.tier):
		inter.subscriptions[event_data.tier] += 1
	else:
		inter.subscriptions[event_data.tier] = 1
	user_interactions_updated.emit(user_id)
#endregion


#region Save/Load
func start_new_summary() -> void:
	_log.i("Starting new summary")
	if summary:
		update_user_interactions()
		save_stored_summary()
		delete_current_summary_file()
	summary = RSSummary.new()
	summary.stream_start = int(Time.get_unix_time_from_system())
	_log.i("New summary started on %s" % [RSUtl.unix_to_string(summary.stream_start)])


func load_summary() -> void:
	if FileAccess.file_exists(current_summary_file_path):
		var summary_data: Dictionary = RSUtl.load_json(current_summary_file_path)
		summary = RSSummary.from_json(summary_data)
		_log.i("Loading summary started on %s from %s" % [RSUtl.unix_to_string(summary.stream_start), current_summary_file_path])
	else:
		start_new_summary()


func save_current_summary() -> void:
	if !DirAccess.dir_exists_absolute(RSSettings.get_summaries_path()):
		RSUtl.make_path(RSSettings.get_summaries_path())
	if summary:
		_log.i("Saving summary file to %s" % current_summary_file_path)
		summary.stream_stopped = int(Time.get_unix_time_from_system())
		RSUtl.save_to_json(current_summary_file_path, summary.to_dict())
	else:
		_log.w("Cannot save summary. Summary not present.")


func save_stored_summary() -> void:
	if summary:
		var file_path: String = stored_summary_file_path % RSUtl.unix_to_string_filepath(summary.stream_start, true)
		_log.i("Saving stored summary file to %s" % file_path)
		RSUtl.save_to_json(file_path, summary.to_dict())
	else:
		_log.w("Cannot save stored summary. Summary not present.")


func delete_current_summary_file() -> void:
	_log.i("Deleting summary")
	if FileAccess.file_exists(current_summary_file_path):
		OS.move_to_trash(current_summary_file_path)
	summary = null
#endregion


#region Utilities
func update_user_interactions() -> void:
	if not summary:
		_log.e("Updating user interactions: Summary is null!")
		return
	
	_log.i("Updating users with summary interactions")
	for user_id: int in summary.user_interactions:
		var user: RSUser = RS.user_mng.get_known_user_from_user_id(user_id)
		if not user.global_interactions:
			user.global_interactions = RSUser.Interactions.new()
		
		var current_interactions: RSUser.Interactions = summary.user_interactions[user_id]
		user.global_interactions.merge_current_interations(current_interactions)
		RS.user_mng.save_user(user)


func has_current_user(user_id: int) -> bool:
	if not summary: return false
	return summary.user_interactions.has(user_id)


## null when no summary is loaded yet (before "Save & Start Overlay") or when
## the user has no entry in it.
func get_user_current_interactions(user_id: int) -> RSUser.Interactions:
	if not summary: return null
	return summary.user_interactions.get(user_id, null)
#endregion


#region Utilities Private
func _init_interaction(user_id: int) -> void:
	if not has_current_user(user_id):
		summary.user_interactions[user_id] = RSUser.Interactions.new()
		summary.user_interactions[user_id].is_global = false


func _add_interaction_from_chat(t_message: TwitchChatMessage) -> void:
	var user_id: int = int(t_message.chatter_user_id)
	var message: String = t_message.message.text
	var cheer: TwitchChatMessage.Cheer = t_message.cheer
	var message_type: TwitchChatMessage.MessageType = t_message.message_type
	
	_init_interaction(user_id)
	var inter: RSUser.Interactions = summary.user_interactions[user_id]
	
	if message.begins_with("!"):
		var is_real_command = _is_command(message)
		if is_real_command:
			inter.commands_count += 1
		else:
			inter.fake_commands_count += 1
	else:
		inter.messages_count += 1
		if cheer:
			inter.bits_count += cheer.bits
		if message_type == TwitchChatMessage.MessageType.power_ups_gigantified_emote:
			inter.gigantify_count += 1
	user_interactions_updated.emit(user_id)


func _is_command(message: String) -> bool:
	for command: TwitchCommand in TwitchCommand.ALL_COMMANDS:
		if command.command == message.lstrip("!"):
			return true
	return false


func _notification(what: int) -> void:
	const catch: Array = [
		NOTIFICATION_CRASH,
		NOTIFICATION_WM_CLOSE_REQUEST,
	]
	if what in catch:
		save_current_summary()
#endregion


class RSSummary:
	var stream_start: int # UNIX time
	var stream_stopped: int # UNIX time
	var user_interactions: Dictionary[int, RSUser.Interactions] = {} # {user_id, count}
	## Relay cheer ids already counted (RSSummaryMng._on_cheered), the newest
	## RSEffects.PAID_SEEN_CAP. Saved as "counted_cheer_ids"; older summary
	## files without it load with none.
	var counted_cheers := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)
	## Relay redemption ids already counted (RSSummaryMng._on_channel_points_redeemed),
	## the newest RSEffects.PAID_SEEN_CAP. Saved as "counted_redemption_ids";
	## older summary files without it load with none.
	var counted_redemptions := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)
	## Relay raid and sub ids already counted ("raid:<id>" / "subscribe:<id>",
	## RSSummaryMng._audience_already_counted), the newest
	## RSEffects.PAID_SEEN_CAP. Saved as "counted_audience_ids"; older summary
	## files without it load with none.
	var counted_audience := RSEffects.SeenIds.new(RSEffects.PAID_SEEN_CAP)

	func to_dict() -> Dictionary:
		var data: Dictionary = {}
		data["stream_start"] = stream_start
		data["stream_stopped"] = stream_stopped
		data["counted_cheer_ids"] = counted_cheers.ids()
		data["counted_redemption_ids"] = counted_redemptions.ids()
		data["counted_audience_ids"] = counted_audience.ids()
		data["user_interactions"] = {}
		for user_id: int in user_interactions:
			data["user_interactions"][user_id] = user_interactions[user_id].to_dict()
		return data
	
	
	func get_chatters_user_ids() -> Array[int]:
		var chatters_ids: Array[int] = []
		for user_id: int in user_interactions:
			chatters_ids.append(user_id)
		return chatters_ids
	
	
	func get_cheerers_user_ids() -> Array[int]:
		var cheerers_ids: Array[int] = []
		return cheerers_ids
	
	
	#func get_gigantifiers_user_ids() -> Array[int]:
		#var gigantifiers_ids: Array[int] = []
		#return gigantifiers_ids
	
	
	func get_subscribers_user_ids() -> Array[int]:
		var chatters_ids: Array[int] = []
		for user_id: int in user_interactions:
			var inter: RSUser.Interactions = user_interactions[user_id]
			if inter.subscriptions_count > 0:
				chatters_ids.append(user_id)
		return chatters_ids
	
	
	func get_raiders_user_ids() -> Array[int]:
		var chatters_ids: Array[int] = []
		for user_id: int in user_interactions:
			var inter: RSUser.Interactions = user_interactions[user_id]
			if inter.raids_in_count > 0:
				chatters_ids.append(user_id)
		return chatters_ids
	
	
	static func from_json(data: Dictionary) -> RSSummary:
		var new_summary: RSSummary = RSSummary.new()
		new_summary.stream_start = data.get("stream_start", Time.get_unix_time_from_system())
		new_summary.stream_stopped = data.get("stream_stopped", Time.get_unix_time_from_system())
		new_summary.user_interactions = {}
		var counted_v: Variant = data.get("counted_cheer_ids", [])
		if counted_v is Array:
			new_summary.counted_cheers.restore(counted_v)
		var counted_r: Variant = data.get("counted_redemption_ids", [])
		if counted_r is Array:
			new_summary.counted_redemptions.restore(counted_r)
		var counted_a: Variant = data.get("counted_audience_ids", [])
		if counted_a is Array:
			new_summary.counted_audience.restore(counted_a)
		for user_id_s: String in data.get("user_interactions", {}):
			var user_id: int = int(user_id_s)
			var interactions_data: Dictionary = data.get("user_interactions")[user_id_s]
			var interactions: RSUser.Interactions = RSUser.Interactions.from_dict(interactions_data)
			new_summary.user_interactions[user_id] = interactions
		return new_summary
