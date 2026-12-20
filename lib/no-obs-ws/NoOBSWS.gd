extends Node
class_name NoOBSWS

const NoOBSAuthenticator := preload("res://lib/no-obs-ws/Authenticator.gd")
const NoOBSEnums := preload("res://lib/no-obs-ws/Utility/Enums.gd")

static var _log: TwitchLogger = TwitchLogger.new(&"NoOBSWS")

var _ws: WebSocketPeer
# {request_id: NoOBSRequestResponse}
var _requests: Dictionary = {}
var _batch_requests: Dictionary = {}

signal connection_ready()
signal connection_failed()
signal connection_closed_clean(code: int, reason: String)

signal error(message: String)
signal event_received(event: NoOBSMessage)
signal _auth_required()

signal scenes_updated

var is_state_open : bool:
	get():
		return _ws != null and _ws.get_ready_state() == WebSocketPeer.STATE_OPEN

## True once OBS answered our Identify with Identified on the current socket
## (requests are only accepted from then on). False again when it closes.
var is_identified := false

# ============================ Turn Stream Off =================================
# The OBS connection is used for Turn Stream Off only (RSCustom: the "Turn
# Stream Off" Power-up, a premium Bits effect via the nivek relay, ending in
# stop_stream after the 10 s countdown). The rest of this module (start(),
# start_connection(), the floating-menu OBS buttons) stays disabled, see
# RSMain.start_everything.
# Connection rule: connect only after the overlay was started (RSMain startup
# rule: nothing opens a connection at launch) and only while
# RSSettings.turn_stream_off_power_up_enabled is on (turn_stream_off_wanted).
# sync_turn_stream_off_connection() applies that: RSMain calls it from
# _start_sources, the config window when the toggle or the OBS fields change.
# With the toggle off nothing connects and an open socket is closed.
# Secrets: the password and anything derived from it (the Identify
# authentication string, the base64 secret) are never logged.

## Seconds stop_stream() waits for the connection (and Identified) when it is
## not up yet at the end of the countdown.
const STOP_STREAM_CONNECT_WAIT_S := 5.0
## Sockets opened (connect_to_obsws calls that got as far as connect_to_url).
## Read by the smoke test.
var connect_attempts: int = 0
## StopStream requests sent / not sent because OBS could not be reached.
var stop_stream_sent: int = 0
var stop_stream_failed: int = 0


## True when the Turn Stream Off Power-up toggle is switched on.
static func turn_stream_off_wanted(s: RSSettings) -> bool:
	return s != null and s.turn_stream_off_power_up_enabled


## ws:// URL for an OBS host and port, or "" when either is unusable. A host
## without a scheme gets "ws://" (OBS WebSocket listens on plain ws locally).
static func obs_url(host: String, port: int) -> String:
	var h := host.strip_edges().trim_suffix("/")
	if h.is_empty() or port < 1 or port > 65535:
		return ""
	if not (h.begins_with("ws://") or h.begins_with("wss://")):
		h = "ws://" + h
	return "%s:%d" % [h, port]


## True when the OBS host and port are set to something connect_to_obsws can use.
func has_connection_settings() -> bool:
	return not obs_url(RS.settings.obs_websocket_url, RS.settings.obs_websocket_port).is_empty()


## True while a socket exists (connecting, open or closing).
func has_socket() -> bool:
	return _ws != null


## Connects or disconnects to match the Turn Stream Off toggle (see the notes
## above). `reconnect`: drop an existing socket and connect again (the host,
## port or password changed). A no-op before the overlay is started.
func sync_turn_stream_off_connection(reconnect: bool = false) -> void:
	if not RS.overlay_active:
		return
	if not turn_stream_off_wanted(RS.settings):
		if _ws != null:
			_log.i("Turn Stream Off toggle is off: closing the OBS connection.")
			disconnect_obs()
		return
	if not has_connection_settings():
		if _ws != null:
			disconnect_obs()
		_log.w("Turn Stream Off is on, but the OBS WebSocket host or port is not set.")
		return
	if reconnect or _ws == null:
		connect_to_obsws(RS.settings.obs_websocket_port, RS.settings.obs_websocket_password)


## Closes the socket (if any). Requests still waiting for an answer never get one.
func disconnect_obs() -> void:
	is_identified = false
	if _ws != null:
		_ws.close()
		_ws = null

var is_stream_on := true:
	set(val):
		is_stream_on = val
		scenes_updated.emit()
var is_mic_muted := false:
	set(val):
		is_mic_muted = val
		scenes_updated.emit()
		var scene: String = obs_name(&"obs_overlay_scene")
		var mute_icon_id = await get_scene_item_id(scene, obs_name(&"obs_mute_icon_source"))
		set_item_enabled(scene, mute_icon_id, val)
var is_brave_muted := false:
	set(val):
		is_brave_muted = val
		scenes_updated.emit()
var is_pixelate_on := false:
	set(val):
		is_pixelate_on = val
		scenes_updated.emit()


## The configured OBS scene/source/filter name for `key` (an
## RSSettings.OBS_NAME_DEFAULTS property; the default without settings).
static func obs_name(key: StringName) -> String:
	if RS.settings == null:
		return str(RSSettings.OBS_NAME_DEFAULTS.get(key, ""))
	return RS.settings.obs_name(key)


func start():
	_log.i("Module Started. Not connected to WS.")
	event_received.connect(_on_event_received)
	
	var has_all := true
	if !RS.settings.obs_websocket_url: has_all = false
	elif !RS.settings.obs_websocket_port: has_all = false
	
	if !has_all:
		_log.w("Missing settings for OBS Autoconnect")
		return
	if RS.settings.obs_autoconnect:
		start_connection()


func start_connection() -> void:
	_log.i("Connecting to %s:%s" % [RS.settings.obs_websocket_url, RS.settings.obs_websocket_port])
	connect_to_obsws(RS.settings.obs_websocket_port, RS.settings.obs_websocket_password)
	if !is_state_open:
		await connection_ready
	
	# The mic / browser inputs and the pixelate filter are Kevin's OBS names
	# (configurable, RSSettings.OBS_NAME_DEFAULTS): only read with
	# kevin_channel_extras on. The stream status is generic.
	if RSCustom.kevin_extras_on():
		is_mic_muted = await get_input_mute(obs_name(&"obs_mic_input"))
		is_brave_muted = await get_input_mute(obs_name(&"obs_browser_input"))
	is_stream_on = await get_stream_status()
	if RSCustom.kevin_extras_on():
		is_pixelate_on = await get_item_filter_enabled(obs_name(&"obs_pixelate_source"), obs_name(&"obs_pixelate_filter"))
	

## Mute-state reads started by refresh_input_mute (read by the smoke test).
var input_mute_refreshes: int = 0


## The OBS name of an audio input (`key`: &"obs_mic_input" or
## &"obs_browser_input") was changed in the config window. While OBS is
## connected (Identified) and kevin_channel_extras is on (start_connection only
## reads these inputs then), the cached mute state (is_mic_muted /
## is_brave_muted) still belongs to the previous input, so it is read again
## for the new one. If the name changes again before OBS answers, the older
## answer is dropped (the newer read sets it). Any other key: nothing to do.
func refresh_input_mute(key: StringName) -> void:
	if key != &"obs_mic_input" and key != &"obs_browser_input":
		return
	if not is_identified or not RSCustom.kevin_extras_on():
		return
	var input_name := obs_name(key)
	input_mute_refreshes += 1
	var muted: bool = await get_input_mute(input_name)
	if obs_name(key) != input_name:
		return
	if key == &"obs_mic_input":
		is_mic_muted = muted
	else:
		is_brave_muted = muted


func _on_event_received(event: NoOBSMessage) -> void:
	var data := event.get_data()
	if !data.has("event_type"): return
	if data.event_type == "StreamStateChanged":
		is_stream_on = data.event_data.output_active
	if data.event_type == "InputMuteStateChanged":
		var input_name: String = str(data.event_data.input_name)
		if input_name == obs_name(&"obs_mic_input"):
			is_mic_muted = data.event_data.input_muted
		elif input_name == obs_name(&"obs_browser_input"):
			is_brave_muted = data.event_data.input_muted

## OBS omits responseData entirely when a request fails -- an unknown source,
## scene or filter name, for instance. Every getter below used to dereference it
## unconditionally, which turned a routine "no such source" into a script error
## mid-poll. Returns null on failure and names the request that failed.
func _response_data(response: Dictionary, request_type: String) -> Variant:
	if response.has("response_data"):
		return response.response_data
	var status: Dictionary = response.get("request_status", {})
	_log.w("%s failed: %s" % [request_type, status.get("comment", "no response_data in reply")])
	return null


func get_stream_status() -> bool:
	var request_type = "GetStreamStatus"
	var request := make_generic_request(request_type)
	await request.response_received
	var response = request.message.get_data()
	var data = _response_data(response, request_type)
	return false if data == null else data.output_active as bool

func get_scene_item_id(scene_name : String, source_name: String) -> int:
	var request_type = "GetSceneItemId"
	var request_data = {"scene_name": scene_name, "source_name": source_name}
	var request := make_generic_request(request_type, request_data)
	await request.response_received
	var response = request.message.get_data()
	var data = _response_data(response, request_type)
	return -1 if data == null else data.scene_item_id as int


func get_item_enabled(scene_name: String, item_id: int) -> bool:
	var request_type = "GetSceneItemEnabled"
	var request_data = {"scene_name": scene_name, "scene_item_id": item_id}
	var request = make_generic_request(request_type, request_data)
	await request.response_received
	var response = request.message.get_data()
	var data = _response_data(response, request_type)
	return false if data == null else data.scene_item_enabled


func set_item_enabled(scene_name: String, item_id: int, val: bool) -> void:
	var request_type = "SetSceneItemEnabled"
	var request_data = {"scene_name": scene_name, "scene_item_id": item_id, "scene_item_enabled": val}
	make_generic_request(request_type, request_data)


func get_input_mute(input_name: String) -> bool:
	var request_type = "GetInputMute"
	var request_data = {"input_name": input_name}
	var request = make_generic_request(request_type, request_data)
	await request.response_received
	var response = request.message.get_data()
	var data = _response_data(response, request_type)
	return false if data == null else data.input_muted


func set_input_mute(input_name: String, val: bool) -> void:
	var request_type = "SetInputMute"
	var request_data = {"input_name": input_name, "input_muted": val}
	make_generic_request(request_type, request_data)


func get_item_filter_enabled(source_name: String, filter_name: String) -> bool:
	var request_type = "GetSourceFilter"
	var request_data = {
			"source_name": source_name,
			"filter_name": filter_name
		}
	var request = make_generic_request(request_type, request_data)
	await request.response_received
	var response = request.message.get_data()
	var data = _response_data(response, request_type)
	return false if data == null else data.filter_enabled


func set_item_filter_enabled(source_name: String, filter_name: String, filter_enabled: bool) -> void:
	var request_type = "SetSourceFilterEnabled"
	var request_data = {
			"source_name": source_name,
			"filter_name": filter_name,
			"filter_enabled": filter_enabled
		}
	make_generic_request(request_type, request_data)


func get_item_filter_setting(source_name: String, filter_name: String) -> Dictionary:
	var request_type = "GetSourceFilter"
	var request_data = {
			"source_name": source_name,
			"filter_name": filter_name
		}
	var request = make_generic_request(request_type, request_data)
	await request.response_received
	var response = request.message.get_data()
	var data = _response_data(response, request_type)
	return {} if data == null else data.filter_settings


func set_item_filter_setting(source_name: String, filter_name: String, filter_settings: Dictionary) -> void:
	var request_type = "SetSourceFilterSettings"
	var request_data = {
			"sourceName": source_name,
			"filterName": filter_name,
			"filterSettings": filter_settings,
			"overlay": true
		}
	var res: NoOBSRequestResponse = make_generic_request(request_type, request_data, false)
	await res.response_received


func toggle_mic_mute() -> void:
	is_mic_muted = !is_mic_muted
	set_input_mute(obs_name(&"obs_mic_input"), is_mic_muted)
func toggle_brave_mute() -> void:
	is_brave_muted = !is_brave_muted
	set_input_mute(obs_name(&"obs_browser_input"), is_brave_muted)


## Sends OBS StopStream (the end of the Turn Stream Off countdown). If OBS is
## not connected yet, connects first (only while the Turn Stream Off toggle is
## on) and waits up to STOP_STREAM_CONNECT_WAIT_S for Identified. So turning
## the toggle off, or clearing the OBS host/port and saving it, during the
## countdown closes the socket and no StopStream is sent when it ends.
func stop_stream() -> void:
	if not is_identified:
		if not RS.overlay_active or not turn_stream_off_wanted(RS.settings):
			stop_stream_failed += 1
			_log.w("StopStream not sent: OBS is not connected and the Turn Stream Off toggle is off (or the overlay is not started).")
			return
		if _ws == null:
			connect_to_obsws(RS.settings.obs_websocket_port, RS.settings.obs_websocket_password)
		var deadline := Time.get_ticks_msec() + int(STOP_STREAM_CONNECT_WAIT_S * 1000.0)
		while not is_identified and _ws != null and Time.get_ticks_msec() < deadline:
			await get_tree().process_frame
		if not is_identified:
			stop_stream_failed += 1
			_log.e("StopStream not sent: could not connect to OBS at %s." % obs_url(RS.settings.obs_websocket_url, RS.settings.obs_websocket_port))
			return
	var request_type = "StopStream"
	var request_data = {}
	stop_stream_sent += 1
	_log.i("Sending StopStream to OBS.")
	var request = make_generic_request(request_type, request_data)
	await request.response_received
	var status: Dictionary = request.message.get_data().get("request_status", {}) if request.message != null else {}
	_log.i("StopStream answered: result=%s code=%s" % [status.get("result", "?"), status.get("code", "?")])


func restart_media(media_name) -> void:
	var request_type = "TriggerMediaInputAction"
	var request_data = {"input_name": media_name, "media_action": "OBS_WEBSOCKET_MEDIA_INPUT_ACTION_RESTART"}
	var request = make_generic_request(request_type, request_data)
	await request.response_received


# ============================ TheYagich OG code ============================
# Opens a new socket (an existing one is closed first). An empty password is
# allowed (OBS with authentication off); if OBS asks for authentication anyway,
# it rejects the Identify and closes the socket. The password is bound to this
# socket's auth handler only (rebound on every call, so a changed password is
# used) and never logged.
func connect_to_obsws(port: int, password: String = "") -> void:
	disconnect_obs()
	var url := obs_url(RS.settings.obs_websocket_url, port)
	if url.is_empty():
		_log.e("OBS WebSocket host or port missing.")
		return
	for c: Dictionary in _auth_required.get_connections():
		_auth_required.disconnect(c["callable"])
	connect_attempts += 1
	_ws = WebSocketPeer.new()
	var err := _ws.connect_to_url(url)
	if err == OK:
		_auth_required.connect(_authenticate.bind(password))
		_log.i("Connecting to %s" % url)
	else:
		_ws = null
		_log.e("Couldn't connect to %s. Error: %s" % [url, error_string(err)])


func make_generic_request(
			request_type: String,
			request_data: Dictionary = {},
			do_convert: bool = true
		) -> NoOBSRequestResponse:
	var response := NoOBSRequestResponse.new()
	var message := NoOBSMessage.new()
	message.do_convert = do_convert
	
	var crypto := Crypto.new()
	var request_id := crypto.generate_random_bytes(16).hex_encode()
	var data := {
		"request_type": request_type,
		"request_id": request_id,
		"request_data": request_data,
	}
	if not do_convert:
		data = {
			"requestType": request_type,
			"requestId": request_id,
			"requestData": request_data,
		}
	message._d.merge(data, true)

	message.op_code = NoOBSEnums.WebSocketOpCode.REQUEST

	response.id = request_id
	response.type = request_type

	_requests[request_id] = response

	_send_message(message)

	return response


func make_batch_request(halt_on_failure: bool = false, execution_type: NoOBSEnums.RequestBatchExecutionType = NoOBSEnums.RequestBatchExecutionType.SERIAL_REALTIME) -> NoOBSBatchRequest:
	var batch_request := NoOBSBatchRequest.new()

	var crypto := Crypto.new()
	var request_id := crypto.generate_random_bytes(16).hex_encode()

	batch_request._id = request_id
	batch_request._send_callback = _send_message

	batch_request.halt_on_failure = halt_on_failure
	batch_request.execution_type = execution_type

	_batch_requests[request_id] = batch_request

	return batch_request


var tick = 0
var tick_freq = 0.2
func _process(d: float) -> void:
	tick += d
	if tick < tick_freq: return
	tick = 0
	if is_instance_valid(_ws):
		_poll_socket()


func _poll_socket() -> void:
	_ws.poll()

	var state = _ws.get_ready_state()
	match state:
		WebSocketPeer.STATE_OPEN:
			while _ws.get_available_packet_count():
				_handle_packet(_ws.get_packet())
		WebSocketPeer.STATE_CLOSING:
			pass
		WebSocketPeer.STATE_CLOSED:
			is_identified = false
			var close_code: int = _ws.get_close_code()
			var close_reason: String = _ws.get_close_reason()
			if close_code == -1:
				connection_failed.emit()
			else:
				connection_closed_clean.emit(close_code, close_reason)
			# Code and reason come from OBS (e.g. 4009 "Authentication failed."
			# for a wrong password); they never hold the password or the
			# Identify authentication string. -1 = not a clean close.
			_log.i("Connection closed. Code %d, reason: \"%s\"" % [close_code, close_reason])
			_ws = null


func _handle_packet(packet: PackedByteArray) -> void:
	var message = NoOBSMessage.from_json(packet.get_string_from_utf8())
	if message == null:
		_log.w("Dropped an OBS WebSocket frame that is not a valid message.")
		return
	_handle_message(message)


func _handle_message(message: NoOBSMessage) -> void:
	match message.op_code:
		NoOBSEnums.WebSocketOpCode.HELLO:
			if message.get("authentication") != null:
				_auth_required.emit(message)
				_log.w("Auth required.")
			else:
				var m = NoOBSMessage.new()
				m.op_code = NoOBSEnums.WebSocketOpCode.IDENTIFY
				_send_message(m)

		NoOBSEnums.WebSocketOpCode.IDENTIFIED:
			is_identified = true
			connection_ready.emit()
			_log.i("Connected.")

		NoOBSEnums.WebSocketOpCode.EVENT:
			event_received.emit(message)

		NoOBSEnums.WebSocketOpCode.REQUEST_RESPONSE:
			var id = message.get_data().get("request_id")
			if id == null:
				_log.e("Received request response, but there was no request id field.")
				error.emit("Received request response, but there was no request id field.")
				return

			var response = _requests.get(id) as NoOBSRequestResponse
			if response == null:
				_log.e("Received request response, but there was no request made with that id.")
				error.emit("Received request response, but there was no request made with that id.")
				return

			response.message = message

			response.response_received.emit()
			_requests.erase(id)

		NoOBSEnums.WebSocketOpCode.REQUEST_BATCH_RESPONSE:
			var id = message.get_data().get("request_id")
			if id == null:
				error.emit("Received batch request response, but there was no request id field.")
				return

			var response = _batch_requests.get(id) as NoOBSBatchRequest
			if response == null:
				error.emit("Received batch request response, but there was no request made with that id.")
				return

			response.response = message

			response.response_received.emit()
			_batch_requests.erase(id)


func _send_message(message: NoOBSMessage) -> void:
	if not _ws:
		_log.e("WebSocket not initialized")
		_log.w("Cannot send message with code: %s" % message.op_code)
		return
	if _ws.get_ready_state() != WebSocketPeer.STATE_OPEN:
		_log.e("WebSocket not open")
		_log.w("Cannot send message with code: %s" % message.op_code)
		return
	_ws.send_text(message.to_obsws_json())


func _authenticate(message: NoOBSMessage, password: String) -> void:
	var authenticator = NoOBSAuthenticator.new(
		password,
		message.authentication.challenge,
		message.authentication.salt,
	)
	var auth_string = authenticator.get_auth_string()
	var m = NoOBSMessage.new()
	m.op_code = NoOBSEnums.WebSocketOpCode.IDENTIFY
	m._d["authentication"] = auth_string
	# Never log the message itself: its authentication string is derived from
	# the password (and with the salt/challenge it can be brute-forced offline).
	_log.i("Authenticating (Identify sent, authentication not logged).")
	_send_message(m)


class NoOBSMessage:
	var op_code: int
	var _d: Dictionary = {"rpc_version": 1}
	var do_convert: bool = true
	
	func _get(property: StringName):
		if property in _d:
			return _d[property]
		else:
			return null
	
	
	func _get_property_list() -> Array:
		var prop_list = []
		_d.keys().map(
			func(x):
				var d = {
					"name": x,
					"type": typeof(_d[x])
				}
				prop_list.append(d)
		)
		return prop_list
	
	
	func to_obsws_json() -> String:
		var data = {
			"op": op_code,
			"d": {}
		}
		if do_convert:
			data.d = snake_to_camel_recursive(_d)
		else:
			data.d = _d
		return JSON.stringify(data)
	
	
	func get_data() -> Dictionary:
		return _d
	
	
	func _to_string() -> String:
		return var_to_str(_d)


	static func from_json(json: String) -> NoOBSMessage:
		var ev = NoOBSMessage.new()
		var dictified = JSON.parse_string(json)

		if dictified == null:
			return null

		dictified = dictified as Dictionary
		ev.op_code = dictified.get("op", -1)
		var data = dictified.get("d", null)
		if data == null:
			return null

		data = data as Dictionary
		ev._d = camel_to_snake_recursive(data)

		return ev


	static func camel_to_snake_recursive(d: Dictionary) -> Dictionary:
		var snaked = {}
		for prop in d:
			prop = prop as String
			if d[prop] is Dictionary:
				snaked[prop.to_snake_case()] = camel_to_snake_recursive(d[prop])
			else:
				snaked[prop.to_snake_case()] = d[prop]
		return snaked


	static func snake_to_camel_recursive(d: Dictionary) -> Dictionary:
		var cameled = {}
		for prop in d:
			prop = prop as String
			if d[prop] is Dictionary:
				cameled[prop.to_camel_case()] = snake_to_camel_recursive(d[prop])
			else:
				cameled[prop.to_camel_case()] = d[prop]
		return cameled


class NoOBSRequestResponse:
	signal response_received()

	var id: String
	var type: String
	var message: NoOBSMessage


class NoOBSBatchRequest:
	@warning_ignore("unused_signal")
	signal response_received()

	var _id: String
	var _send_callback: Callable

	var halt_on_failure: bool = false
	var execution_type: NoOBSEnums.RequestBatchExecutionType = NoOBSEnums.RequestBatchExecutionType.SERIAL_REALTIME

	var requests: Array[NoOBSMessage]
	# {String: int}
	var request_ids: Dictionary

	var response: NoOBSMessage = null

	func send() -> void:
		var message = NoOBSMessage.new()
		message.op_code = NoOBSEnums.WebSocketOpCode.REQUEST_BATCH
		message._d["halt_on_failure"] = halt_on_failure
		message._d["execution_type"] = execution_type
		message._d["request_id"] = _id
		message._d["requests"] = []
		for r in requests:
			message._d.requests.append(NoOBSMessage.snake_to_camel_recursive(r.get_data()))

		_send_callback.call(message)


	func add_request(request_type: String, request_id: String = "", request_data: Dictionary = {}) -> int:
		var message = NoOBSMessage.new()

		if request_id == "":
			var crypto := Crypto.new()
			request_id = crypto.generate_random_bytes(16).hex_encode()

		var data := {
			"request_type": request_type,
			"request_id": request_id,
			"request_data": request_data,
		}

		message._d.merge(data, true)
		message.op_code = NoOBSEnums.WebSocketOpCode.REQUEST

		requests.append(message)
		request_ids[request_id] = requests.size() - 1

		return request_ids[request_id]
