extends Window
class_name RSWinConfig

@onready var lb_twitch_login: Label = %lb_twitch_login
@onready var btn_connect_twitch: Button = %btn_connect_twitch
@onready var lb_twitch_status: Label = %lb_twitch_status
@onready var ln_device_token: LineEdit = %ln_device_token
@onready var lb_relay_status: Label = %lb_relay_status
@onready var ck_chat_notifications: CheckButton = %ck_chat_notifications
@onready var ck_names_on_screen: CheckButton = %ck_names_on_screen
@onready var ck_event_alerts: CheckButton = %ck_event_alerts
@onready var ck_slots_widget: CheckButton = %ck_slots_widget
@onready var ck_kevin_channel_extras: CheckButton = %ck_kevin_channel_extras


func _ready() -> void:
	close_requested.connect(hide)


## Populates the controls from the saved settings. Called by RSMain.start_everything()
## rather than from _ready(): child _ready() runs before RSMain._ready(), so at that
## point RS.settings is still the in-memory default and has not been loaded from disk.
func start() -> void:
	ck_chat_notifications.set_pressed_no_signal(RS.settings.chat_notifications_enabled)
	ck_names_on_screen.set_pressed_no_signal(RS.settings.names_on_screen_enabled)
	ck_event_alerts.set_pressed_no_signal(RS.settings.event_alerts_enabled)
	ck_slots_widget.set_pressed_no_signal(RS.settings.slots_widget_enabled)
	ck_kevin_channel_extras.set_pressed_no_signal(RS.settings.kevin_channel_extras)
	ln_device_token.text = RS.settings.nivek_device_token
	if RS.nivek_relay:
		RS.nivek_relay.status_changed.connect(refresh_relay_status)
	refresh_relay_status()
	# Reflect the Twitch connection: which login's chat we'll subscribe to
	# (RS.settings.broadcaster_name -- see RSTwitcher.apply_chat_identity) and
	# whether we're connected. connected_to_twitch fires when a connect succeeds
	# (manual button or auto_connect), so keep the status label in sync with it.
	RS.twitcher.connected_to_twitch.connect(refresh_twitch_status)
	refresh_twitch_identity()
	refresh_twitch_status()


func toggle() -> void:
	if visible:
		hide()
	else:
		refresh_relay_status()
		popup_centered()


#region Twitch connection
func _on_btn_connect_twitch_pressed() -> void:
	btn_connect_twitch.disabled = true
	lb_twitch_status.text = "Connecting..."
	# connect_to_twitch() applies the chat identity, runs the OAuth setup, and
	# (via the fix in RSTwitcher) subscribes to channel.chat.message so local
	# chat commands work. It is idempotent enough to re-run from this button.
	await RS.twitcher.connect_to_twitch()
	btn_connect_twitch.disabled = false
	refresh_twitch_identity()
	refresh_twitch_status()


## Shows the Twitch login whose chat will be connected -- the broadcaster the
## overlay subscribes to (RS.settings.broadcaster_name).
func refresh_twitch_identity() -> void:
	if not is_node_ready():
		return
	var login: String = RS.settings.broadcaster_name
	if login.is_empty():
		lb_twitch_login.text = "Twitch chat: (no account configured)"
	else:
		lb_twitch_login.text = "Twitch chat: %s" % login


func refresh_twitch_status() -> void:
	if not is_node_ready():
		return
	lb_twitch_status.text = "Connected." if RS.twitcher.is_connected_to_twitch else "Not connected."
#endregion


#region Device token
func _on_btn_apply_token_pressed() -> void:
	apply_device_token()


func _on_ln_device_token_text_submitted(_new_text: String) -> void:
	apply_device_token()


## Saves the token, reconnects the relay with it, and re-points the cheer
## consumers -- enabling the relay changes what RSMain.cheer_source() returns.
func apply_device_token() -> void:
	RS.settings.nivek_device_token = ln_device_token.text.strip_edges()
	# Written now rather than on the save-on-quit path: a token the user has just
	# pasted should survive a crash, and it is the one setting they cannot retype
	# from memory.
	RS.save_settings()
	if RS.nivek_relay:
		RS.nivek_relay.restart()
	RS.rebind_cheer_source()
	refresh_relay_status()


func refresh_relay_status() -> void:
	if not is_node_ready():
		return
	var relay: RSNivekRelay = RS.nivek_relay
	if relay == null:
		lb_relay_status.text = "Relay unavailable."
		return
	match relay.token_source():
		"unset":
			lb_relay_status.text = "No device token set. Bits and overlay commands will not reach this overlay."
		"env":
			lb_relay_status.text = "Using NIVEK_DEVICE_TOKEN from the environment, which overrides this field."
		"file":
			lb_relay_status.text = "Using the token in nivek_relay.env, which overrides this field."
		_:
			lb_relay_status.text = "Connected." if relay.is_ready() else "Connecting..."
#endregion


#region Overlay toggles
func _on_ck_chat_notifications_toggled(toggled_on: bool) -> void:
	RS.settings.chat_notifications_enabled = toggled_on
	RS.mark_settings_dirty()


func _on_ck_names_on_screen_toggled(toggled_on: bool) -> void:
	RS.settings.names_on_screen_enabled = toggled_on
	RS.mark_settings_dirty()


func _on_ck_event_alerts_toggled(toggled_on: bool) -> void:
	RS.settings.event_alerts_enabled = toggled_on
	RS.mark_settings_dirty()


## Slot machine widget for nivek "slots" spins (RSSettings.slots_widget_enabled).
func _on_ck_slots_widget_toggled(toggled_on: bool) -> void:
	RS.settings.slots_widget_enabled = toggled_on
	RS.mark_settings_dirty()


## Kevin's channel-specific triggers (see RSSettings.kevin_channel_extras).
func _on_ck_kevin_channel_extras_toggled(toggled_on: bool) -> void:
	RS.settings.kevin_channel_extras = toggled_on
	RS.mark_settings_dirty()


func _on_btn_debug_pressed() -> void:
	RS.debug_view.visible = !RS.debug_view.visible
#endregion
