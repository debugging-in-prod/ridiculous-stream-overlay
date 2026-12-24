extends PanelContainer
class_name EntryReward


enum Type {TWITCH, LOCAL, NEW}

var reward: RSTwitchReward
## False: nivek can't change this reward (Twitch only lets the application that
## created it do that), so its toggle is disabled.
var manageable: bool = true
var type: Type
var local_filepath: String
var local_icon_filepath: String

signal pressed(entry: EntryReward)


func _ready() -> void:
	if not reward:
		return
	var style_box: StyleBoxFlat = get("theme_override_styles/panel").duplicate()
	style_box.bg_color = Color(reward.background_color)
	set("theme_override_styles/panel", style_box)
	%lb_title.text = reward.title
	%lb_cost.text = str(reward.cost)
	#%ck_is_active.visible = type == Type.TWITCH # TODO
	if type == Type.TWITCH:
		%ck_is_active.button_pressed = reward.is_enabled
		_refresh_toggle()
		if not reward.image_url().is_empty():
			%icon.url = reward.image_url()
			%icon.load_from_url()
	elif local_icon_filepath:
		%icon.texture = load(local_icon_filepath)


func _refresh_toggle(busy: bool = false) -> void:
	%ck_is_active.disabled = busy or not manageable
	%ck_is_active.tooltip_text = "" if manageable else "Twitch only lets the application that created this reward change it."


# Puts the toggle back when the change didn't go through.
func _on_ck_is_active_toggled(toggled_on: bool) -> void:
	if toggled_on == reward.is_enabled: return
	_refresh_toggle(true)
	var res: RSTwitchApi.Result = await RS.twitch_api.update_reward(reward.id, toggled_on, reward.title)
	if res.ok:
		reward.is_enabled = toggled_on
	elif res.code == RSTwitchApi.CODE_REWARD_NOT_MANAGEABLE:
		manageable = false
	%ck_is_active.set_pressed_no_signal(reward.is_enabled)
	_refresh_toggle()


func _on_btn_pressed() -> void:
	pressed.emit(self)
