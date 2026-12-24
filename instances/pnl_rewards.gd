extends PanelContainer


func start() -> void:
	update_local_list()
	# Nothing is requested before the overlay is started.
	RS.overlay_activated.connect(update_twitch_list)


#region Update
func update_twitch_list() -> void:
	var all: RSTwitchApi.Result = await RS.twitch_api.request_rewards(false)
	if not all.ok:
		return # keep the list as it is; RSTwitchApi logged why
	var manageable: RSTwitchApi.Result = await RS.twitch_api.request_rewards(true)
	_update_list(%vb_twitch_list, _entries_from_twitch(all, manageable))


func update_local_list() -> void:
	_update_list(%vb_local_list, _get_entries_rewards_from_disk())


func _update_list(list_node: VBoxContainer, entries: Array[EntryReward]) -> void:
	for child in list_node.get_children():
		child.queue_free()
	for entry: EntryReward in entries:
		list_node.add_child(entry)
#endregion


#region Getters
# `manageable` lists the rewards nivek may change: the others get a disabled
# toggle. When that call failed every toggle stays usable (a refused change is
# put back, EntryReward).
func _entries_from_twitch(all: RSTwitchApi.Result, manageable: RSTwitchApi.Result) -> Array[EntryReward]:
	var manageable_ids: Dictionary = {}
	for reward: RSTwitchReward in RSTwitchApi.rewards_from(manageable):
		manageable_ids[reward.id] = true
	var entries: Array[EntryReward] = []
	for reward: RSTwitchReward in RSTwitchApi.rewards_from(all):
		var entry: EntryReward = preload("res://instances/entries/entry_reward.tscn").instantiate()
		entry.reward = reward
		entry.type = EntryReward.Type.TWITCH
		entry.manageable = not manageable.ok or manageable_ids.has(reward.id)
		entry.pressed.connect(_on_entry_pressed)
		entries.append(entry)
	return entries


func _get_entries_rewards_from_disk() -> Array[EntryReward]:
	var entries: Array[EntryReward] = []
	var files: PackedStringArray = RSUtl.list_file_in_folder(RSSettings.get_redeems_path(), ["json"])
	for file: String in files:
		var d: Dictionary = RSUtl.load_json(RSSettings.get_redeems_path().path_join(file))
		var reward: RSTwitchReward = RSTwitchReward.from_json(d)
		var entry: EntryReward = preload("res://instances/entries/entry_reward.tscn").instantiate()
		entry.reward = reward
		entry.type = EntryReward.Type.LOCAL
		entry.local_filepath = file
		# entry.local_icon_filepath # TODO
		entry.pressed.connect(_on_entry_pressed)
		entries.append(entry)
	return entries
#endregion


#region Signals
func _on_entry_pressed(entry: EntryReward) -> void:
	%pnl_reward_inspector.entry = entry


func _on_btn_reload_from_twitch_pressed() -> void: update_twitch_list()
func _on_btn_reload_local_pressed() -> void: update_local_list()
#endregion
