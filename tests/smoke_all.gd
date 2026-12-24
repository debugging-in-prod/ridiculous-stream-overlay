# Headless smoke test for every overlay feature that can run without a display,
# audio device, network, Twitch, OBS or the nivek relay.
#
# Each feature is triggered through its real code path (floating-menu handler,
# RSCustom command/reward handler, RSTwitcher.on_event for EventSub payloads,
# RSNivekRelay._on_message for relay frames), the scene is advanced, and one line
# is printed per feature:
#   SMOKE <name> OK|FAIL <detail>
# followed by SMOKE_ALL_OK and exit code 0, or SMOKE_ALL_FAIL and exit code 1.
#
# A feature also FAILs if it raised a GDScript error, or an engine error with a
# GDScript backtrace, while it ran (captured with a Logger, Godot 4.5+).
#
# Network is stubbed before RS.start_everything() gets going (it awaits one
# frame first, and this scene's _ready runs inside that frame): the in-memory
# settings lose the Twitch credentials and the relay token/url, the relay env
# vars are unset and the relay's nivek_relay.env cache is pinned empty. On top of
# that, the test refuses to run unless the user data dir is the throwaway one
# passed in RSO_SMOKE_DATA_DIR, so your real settings, tokens, users and the
# relay cursor are never read or written. Use the wrappers:
#   tests/run_smoke.sh  [godot]      (Linux)
#   tests/run_smoke.ps1 [godot.exe]  (Windows)
# Manual run (Linux, native Godot):
#   D=$(mktemp -d); RSO_SMOKE_DATA_DIR=$D XDG_DATA_HOME=$D <godot> --headless --path <repo> res://tests/smoke_all.tscn
extends Node

const BOOT_TIMEOUT_S := 15.0
const SMOKE_USER_ID := 990000001
const SMOKE_USER := "rso_smoke_user"
const LB_RIGIDBODY_SCRIPT := preload("res://instances/objects/lb_rigidbody.gd")
# Slots runs are shortened to this fraction (RSCustom.slots_seconds_scale):
# a win then lasts ~1 s, a loss ~0.7 s.
const SLOTS_TEST_SCALE := 0.2
# Roulette runs are shortened to this fraction (RSRoulette.roulette_seconds_scale):
# a win then lasts ~0.75 s, a loss ~0.63 s.
const ROULETTE_TEST_SCALE := 0.1


## Collects errors raised while a feature runs. Called from any thread.
class SmokeLogger extends Logger:
	var _mutex := Mutex.new()
	var _errors: PackedStringArray = []
	## While true, every error and warning (engine or script, with or without a
	## backtrace) and every error message logged on the main thread is also kept
	## in _all (settings_retired_*: a load must log nothing).
	var capture_all := false
	var _all: PackedStringArray = []
	## While true, every non-error message printed on the main thread (print,
	## print_rich, i.e. TwitchLogger info lines) is kept in _prints
	## (follow_alert_logging).
	var capture_prints := false
	var _prints: PackedStringArray = []

	func _log_error(function: String, file: String, line: int, code: String, rationale: String,
			_editor_notify: bool, error_type: int, script_backtraces: Array[ScriptBacktrace]) -> void:
		if capture_all and OS.get_thread_caller_id() == OS.get_main_thread_id():
			_mutex.lock()
			_all.append("%s %s:%d %s (%s)" % ["WARNING" if error_type == ERROR_TYPE_WARNING else "ERROR",
				file, line, rationale if not rationale.is_empty() else code, function])
			_mutex.unlock()
		if error_type == ERROR_TYPE_WARNING:
			return
		# Only errors caused by game code: GDScript errors, or engine errors that
		# carry a GDScript backtrace. Engine noise with no script on the stack
		# (leaks at exit, headless driver chatter) is ignored.
		if error_type != ERROR_TYPE_SCRIPT and script_backtraces.is_empty():
			return
		var where := "%s:%d" % [file, line]
		if not script_backtraces.is_empty() and script_backtraces[0].get_frame_count() > 0:
			where = "%s:%d" % [script_backtraces[0].get_frame_file(0), script_backtraces[0].get_frame_line(0)]
		var msg := rationale if not rationale.is_empty() else code
		_mutex.lock()
		_errors.append("%s %s (%s)" % [where, msg, function])
		_mutex.unlock()

	func _log_message(message: String, error: bool) -> void:
		if capture_prints and not error and OS.get_thread_caller_id() == OS.get_main_thread_id():
			_mutex.lock()
			_prints.append(message.strip_edges())
			_mutex.unlock()
		if capture_all and error and OS.get_thread_caller_id() == OS.get_main_thread_id():
			_mutex.lock()
			_all.append("MESSAGE " + message.strip_edges())
			_mutex.unlock()

	func take_all() -> PackedStringArray:
		_mutex.lock()
		var out := _all.duplicate()
		_all.clear()
		_mutex.unlock()
		return out

	func take_prints() -> PackedStringArray:
		_mutex.lock()
		var out := _prints.duplicate()
		_prints.clear()
		_mutex.unlock()
		return out

	func take() -> PackedStringArray:
		_mutex.lock()
		var out := _errors.duplicate()
		_errors.clear()
		_mutex.unlock()
		return out


## Fake OBS WebSocket v5 server for the Turn Stream Off checks: TCPServer +
## WebSocketPeer.accept_stream on 127.0.0.1, a free port picked by the OS (or a
## random one). Never touches a real OBS. Protocol: on open it sends Hello (op
## 0) with an authentication challenge + salt; Identify (op 1) must carry
## rpcVersion 1 and base64(sha256(base64(sha256(password + salt)) + challenge))
## (computed here independently of lib/no-obs-ws/Authenticator.gd), else the
## socket is closed with 4009; Identified (op 2) follows. Requests (op 6) from
## an identified peer are recorded by requestType (and requestData) and
## answered with a successful RequestResponse (op 7); GetInputMute answers from
## input_muted (an unknown input fails with code 600 and no responseData, as
## OBS does), SetInputMute updates it, and GetSceneItemId / GetStreamStatus /
## GetSourceFilter get fixed responseData. send_event pushes an Event (op 5) to
## the identified peers. Driven by poll(), called by the test.
class FakeObsServer extends RefCounted:
	var password: String
	var challenge: String
	var salt: String
	## Password-derived values the client must never log.
	var secret_b64: String
	var expected_auth: String
	var server := TCPServer.new()
	var port: int = 0
	var connections: int = 0
	var identified: int = 0
	var auth_failures: int = 0
	## requestType of every request received from an identified peer, in order.
	var requests: Array[String] = []
	## requestData of each of those requests (same order).
	var request_data: Array[Dictionary] = []
	## Input name -> muted, for GetInputMute / SetInputMute.
	var input_muted: Dictionary = {}
	var responses_sent: int = 0
	var _peers: Array[WebSocketPeer] = []
	## instance id -> {hello: bool, identified: bool}
	var _state: Dictionary = {}

	func _init(p_password: String) -> void:
		password = p_password
		var c := Crypto.new()
		challenge = Marshalls.raw_to_base64(c.generate_random_bytes(32))
		salt = Marshalls.raw_to_base64(c.generate_random_bytes(32))
		secret_b64 = Marshalls.raw_to_base64((password + salt).sha256_buffer())
		expected_auth = Marshalls.raw_to_base64((secret_b64 + challenge).sha256_buffer())

	## Listens on 127.0.0.1: port 0 (the OS picks a free one), else random ports.
	func listen() -> bool:
		if server.listen(0, "127.0.0.1") == OK and server.get_local_port() > 0:
			port = server.get_local_port()
			return true
		server.stop()
		for _i in 30:
			var p := randi_range(40000, 60999)
			if server.listen(p, "127.0.0.1") == OK:
				port = p
				return true
		return false

	func poll() -> void:
		while server.is_listening() and server.is_connection_available():
			var tcp := server.take_connection()
			if tcp == null:
				break
			var ws := WebSocketPeer.new()
			if ws.accept_stream(tcp) == OK:
				_peers.append(ws)
				_state[ws.get_instance_id()] = {"hello": false, "identified": false}
				connections += 1
		for ws: WebSocketPeer in _peers.duplicate():
			ws.poll()
			var st := ws.get_ready_state()
			if st == WebSocketPeer.STATE_OPEN:
				var stt: Dictionary = _state[ws.get_instance_id()]
				if not stt["hello"]:
					stt["hello"] = true
					_send(ws, 0, {"obsWebSocketVersion": "5.5.0", "rpcVersion": 1,
						"authentication": {"challenge": challenge, "salt": salt}})
				while ws.get_available_packet_count() > 0:
					_handle(ws, stt, ws.get_packet().get_string_from_utf8())
			elif st == WebSocketPeer.STATE_CLOSED:
				_peers.erase(ws)
				_state.erase(ws.get_instance_id())

	func _handle(ws: WebSocketPeer, stt: Dictionary, text: String) -> void:
		var msg: Variant = JSON.parse_string(text)
		if typeof(msg) != TYPE_DICTIONARY:
			return
		var op := int((msg as Dictionary).get("op", -1))
		var d_v: Variant = (msg as Dictionary).get("d")
		var d: Dictionary = d_v if d_v is Dictionary else {}
		match op:
			1:
				if str(d.get("authentication", "")) == expected_auth and int(d.get("rpcVersion", 0)) == 1:
					stt["identified"] = true
					identified += 1
					_send(ws, 2, {"negotiatedRpcVersion": 1})
				else:
					auth_failures += 1
					ws.close(4009, "Authentication failed.")
			6:
				if not stt["identified"]:
					ws.close(4007, "Not identified.")
					return
				var t := str(d.get("requestType", ""))
				var rd_v: Variant = d.get("requestData")
				var rd: Dictionary = rd_v if rd_v is Dictionary else {}
				requests.append(t)
				request_data.append(rd)
				var resp := {"requestType": t, "requestId": d.get("requestId", ""),
					"requestStatus": {"result": true, "code": 100}}
				match t:
					"GetInputMute":
						var input := str(rd.get("inputName", ""))
						if input_muted.has(input):
							resp["responseData"] = {"inputMuted": bool(input_muted[input])}
						else:
							resp["requestStatus"] = {"result": false, "code": 600,
								"comment": "No source was found by the name of `%s`." % input}
					"SetInputMute":
						input_muted[str(rd.get("inputName", ""))] = bool(rd.get("inputMuted", false))
					"GetSceneItemId":
						resp["responseData"] = {"sceneItemId": 7}
					"GetStreamStatus":
						resp["responseData"] = {"outputActive": true}
					"GetSourceFilter":
						resp["responseData"] = {"filterEnabled": false, "filterSettings": {}}
				_send(ws, 7, resp)
				responses_sent += 1

	func _send(ws: WebSocketPeer, op: int, d: Dictionary) -> void:
		ws.send_text(JSON.stringify({"op": op, "d": d}))

	## Sends an Event (op 5) to every open, identified peer; returns how many.
	func send_event(event_type: String, event_data: Dictionary) -> int:
		var n := 0
		for ws: WebSocketPeer in _peers:
			if ws.get_ready_state() == WebSocketPeer.STATE_OPEN and _state.get(ws.get_instance_id(), {}).get("identified", false):
				_send(ws, 5, {"eventType": event_type, "eventIntent": 8, "eventData": event_data})
				n += 1
		return n

	## Requests of `type` received so far whose requestData holds every
	## field of `fields` (numbers compared as floats: JSON has no ints).
	func count_requests(type: String, fields: Dictionary = {}) -> int:
		var n := 0
		for i in requests.size():
			if requests[i] != type:
				continue
			var match_all := true
			for k: String in fields:
				var got: Variant = request_data[i].get(k)
				var want: Variant = fields[k]
				if typeof(want) == TYPE_INT or typeof(want) == TYPE_FLOAT:
					match_all = match_all and (typeof(got) == TYPE_INT or typeof(got) == TYPE_FLOAT) and is_equal_approx(float(got), float(want))
				else:
					match_all = match_all and typeof(got) == typeof(want) and got == want
			if match_all:
				n += 1
		return n

	## Open peers that completed Identify.
	func identified_peers() -> int:
		var n := 0
		for ws: WebSocketPeer in _peers:
			if ws.get_ready_state() == WebSocketPeer.STATE_OPEN and _state.get(ws.get_instance_id(), {}).get("identified", false):
				n += 1
		return n

	func open_peers() -> int:
		var n := 0
		for ws: WebSocketPeer in _peers:
			if ws.get_ready_state() == WebSocketPeer.STATE_OPEN:
				n += 1
		return n

	func stop() -> void:
		for ws: WebSocketPeer in _peers:
			ws.close()
		_peers.clear()
		_state.clear()
		server.stop()

## Stub HTTP server for the diagnostics checks (RSDiagnostics): TCPServer on
## 127.0.0.1, a free port picked by the OS (or a random one). Records every
## request (method, path, lower-case headers, body) and answers status_code
## with "{}" (plus extra_headers, e.g. "Retry-After: 90\r\n"). Loopback only:
## no real network. Driven by poll(), called by the test.
class FakeHttpServer extends RefCounted:
	var server := TCPServer.new()
	var port: int = 0
	var status_code: int = 200
	## Extra response header lines, each ending in "\r\n".
	var extra_headers: String = ""
	## {method: String, path: String, headers: Dictionary, body: String}
	var requests: Array[Dictionary] = []
	var _conns: Array[Dictionary] = []

	func listen() -> bool:
		if server.listen(0, "127.0.0.1") == OK and server.get_local_port() > 0:
			port = server.get_local_port()
			return true
		server.stop()
		for _i in 30:
			var p := randi_range(40000, 60999)
			if server.listen(p, "127.0.0.1") == OK:
				port = p
				return true
		return false

	func url(path: String = "/api/overlay/diagnostics") -> String:
		return "http://127.0.0.1:%d%s" % [port, path]

	func poll() -> void:
		while server.is_listening() and server.is_connection_available():
			var tcp := server.take_connection()
			if tcp == null:
				break
			_conns.append({"peer": tcp, "buf": PackedByteArray(), "done": false})
		for c: Dictionary in _conns.duplicate():
			var peer: StreamPeerTCP = c["peer"]
			peer.poll()
			if peer.get_status() != StreamPeerTCP.STATUS_CONNECTED:
				_conns.erase(c)
				continue
			var n := peer.get_available_bytes()
			if n > 0:
				var got: Array = peer.get_partial_data(n)
				if int(got[0]) == OK:
					var buf: PackedByteArray = c["buf"]
					buf.append_array(got[1])
					c["buf"] = buf
			if c["done"]:
				continue
			var req := _parse(c["buf"])
			if req.is_empty():
				continue
			c["done"] = true
			requests.append(req)
			var reply := "HTTP/1.1 %d %s\r\nContent-Type: application/json\r\n%sContent-Length: 2\r\nConnection: close\r\n\r\n{}" % [
				status_code, "OK" if status_code < 300 else "Error", extra_headers]
			peer.put_data(reply.to_utf8_buffer())

	func _parse(buf: PackedByteArray) -> Dictionary:
		var head_end := -1
		for i in range(0, buf.size() - 3):
			if buf[i] == 13 and buf[i + 1] == 10 and buf[i + 2] == 13 and buf[i + 3] == 10:
				head_end = i
				break
		if head_end < 0:
			return {}
		var lines := buf.slice(0, head_end).get_string_from_utf8().split("\r\n")
		var first := lines[0].split(" ")
		var headers := {}
		for k in range(1, lines.size()):
			var colon := lines[k].find(":")
			if colon > 0:
				headers[lines[k].substr(0, colon).strip_edges().to_lower()] = lines[k].substr(colon + 1).strip_edges()
		var length := int(str(headers.get("content-length", "0")))
		var body_start := head_end + 4
		if buf.size() < body_start + length:
			return {}
		return {"method": first[0] if first.size() > 0 else "", "path": first[1] if first.size() > 1 else "",
			"headers": headers, "body": buf.slice(body_start, body_start + length).get_string_from_utf8()}

	func stop() -> void:
		for c: Dictionary in _conns:
			(c["peer"] as StreamPeerTCP).disconnect_from_host()
		_conns.clear()
		server.stop()


## effect_queue_watchdog: the probe effect that "never returns" awaits this; it
## is emitted only after the watchdog has given up on it.
signal smoke_watchdog_release

var _logger := SmokeLogger.new()
var _failures: int = 0
var _count: int = 0
var _seq: int = 1000
var _slots_n: int = 0
var _roulette_n: int = 0
var _t0: int


func _ready() -> void:
	_t0 = Time.get_ticks_msec()
	OS.add_logger(_logger)
	_stub_network()
	if not _is_isolated():
		_report("isolation", false, "user data dir '%s' is not inside RSO_SMOKE_DATA_DIR='%s'; run tests/run_smoke.sh or tests/run_smoke.ps1" % [OS.get_user_data_dir(), OS.get_environment("RSO_SMOKE_DATA_DIR")])
		_finish()
		return
	_report("isolation", true, OS.get_user_data_dir())
	# Before RS.start_everything() resumes: records every size change of the
	# config window while it is shown, from launch on (config_shown_once).
	RS.win_config.size_changed.connect(_on_config_size_changed)
	RS.win_config.visibility_changed.connect(_on_config_visibility_changed)
	# Run-wide audio bus watch (audio_buses_runtime): every sound player that
	# enters the tree from here on, including the ones effects spawn at runtime.
	# Connected after RSMain's own node_added hook (RSMain._enter_tree), so it
	# sees the bus that hook assigned.
	get_tree().node_added.connect(_on_audio_node_added)
	_run.call_deferred()


## Size changes of the config window while it was shown, as [from, to]
## (config_shown_once).
var _config_resized_shown: Array = []
## Size the config window was shown at (x < 0 while hidden or not yet shown).
var _config_shown_size := Vector2i(-1, -1)


## Showing a window emits size_changed with an unchanged size: Window.set_visible
## updates the window size and Viewport._set_size emits on the viewport becoming
## allocated, before visibility_changed. So the size is recorded when the window
## is shown and only a later size_changed with a different size counts as a resize.
func _on_config_visibility_changed() -> void:
	var wc: RSWinConfig = RS.win_config
	_config_shown_size = wc.size if wc.visible else Vector2i(-1, -1)


func _on_config_size_changed() -> void:
	var wc: RSWinConfig = RS.win_config
	if not wc.visible or _config_shown_size.x < 0:
		return
	if wc.size != _config_shown_size:
		_config_resized_shown.append([_config_shown_size, wc.size])
		_config_shown_size = wc.size


# ============================== harness =======================================
func _stub_network() -> void:
	OS.unset_environment("NIVEK_DEVICE_TOKEN")
	OS.unset_environment("NIVEK_RELAY_URL")
	OS.unset_environment(RSDiagnostics.ENV_URL)
	# RS has already loaded settings in its _ready (synchronous), but has not yet
	# started twitcher/relay: start_everything() awaits a frame first.
	RS.settings.nivek_device_token = ""
	RS.settings.nivek_relay_url = ""
	RS.settings.auto_connect = false
	RS.settings.client_id = "" # RSSettings.is_twitcher_setup() -> false, RSTwitcher.start() aborts
	RS.settings.client_secret = ""
	RS.child_entered_tree.connect(_on_rs_child_entered)


func _on_rs_child_entered(node: Node) -> void:
	if node is RSNivekRelay:
		# Ignore res://nivek_relay.env even if one exists in the checkout.
		node._env_cache = {}
		node._env_loaded = true
	elif node is RSDiagnostics:
		# Never the real endpoint: a report that somehow got sent outside the
		# diagnostics checks (which point it at their own stub) hits a closed
		# loopback port. The checks count requests themselves.
		node.endpoint_override = DIAG_DEAD_ENDPOINT


func _is_isolated() -> bool:
	var expected := OS.get_environment("RSO_SMOKE_DATA_DIR").replace("\\", "/").trim_suffix("/")
	if expected.is_empty():
		return false
	var actual := OS.get_user_data_dir().replace("\\", "/")
	if OS.get_name() == "Windows":
		return actual.to_lower().begins_with(expected.to_lower())
	return actual.begins_with(expected)


func _report(feature: String, ok: bool, detail: String = "") -> void:
	var errs := _logger.take()
	if not errs.is_empty():
		if ok:
			ok = false
			detail = "raised %d error(s): %s" % [errs.size(), errs[0]]
		else:
			detail += " | first error: %s" % errs[0]
		if errs.size() > 1:
			detail += " (+%d more)" % (errs.size() - 1)
	_count += 1
	if not ok:
		_failures += 1
	print("SMOKE %s %s %s" % [feature, "OK" if ok else "FAIL", detail])


func _begin() -> void:
	_logger.take() # drop anything logged between features
	# Each check starts with no remembered follow (RSMain's cross-source
	# dedupe window would otherwise pair a later check's Twitcher copy with an
	# earlier check's relay copy).
	RS.clear_follow_dedupe()


func _finish() -> void:
	var secs := (Time.get_ticks_msec() - _t0) / 1000.0
	if _failures == 0 and _count > 0:
		print("SMOKE summary: %d features OK in %.1f s" % [_count, secs])
		print("SMOKE_ALL_OK")
		get_tree().quit(0)
	else:
		print("SMOKE summary: %d of %d features FAILED in %.1f s" % [_failures, _count, secs])
		print("SMOKE_ALL_FAIL")
		get_tree().quit(1)


func _physics_frames(n: int) -> void:
	for i in n:
		await get_tree().physics_frame


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


## Polls `cond` every process frame until it returns true or `timeout_s` passes.
func _until(cond: Callable, timeout_s: float) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if cond.call():
			return true
		await get_tree().process_frame
	return cond.call()


func _bodies() -> int:
	return RS.physic_scene.obj_count


## Waits until no new bodies have spawned for 10 physics frames (earlier effects
## spawn over time), so a before/after count belongs to one trigger.
func _settle(timeout_s: float = 4.0) -> void:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	var last := _bodies()
	var stable := 0
	while stable < 10 and Time.get_ticks_msec() < deadline:
		await get_tree().physics_frame
		var now := _bodies()
		stable = stable + 1 if now == last else 0
		last = now


## Feeds one relay event frame; `ts` (the server timestamp on the event, an
## RFC 3339 string) and `id` (the envelope id) are only sent when given. The
## frame gets the next seq from _seq unless an explicit `seq` > 0 is given (then
## _seq is left alone). Returns the seq sent.
func _relay_frame(kind: String, data: Dictionary, ts: String = "", id: String = "", seq: int = 0) -> int:
	if seq <= 0:
		_seq += 1
		seq = _seq
	var ev := {"seq": seq, "kind": kind, "data": data}
	if not ts.is_empty():
		ev["ts"] = ts
	if not id.is_empty():
		ev["id"] = id
	var frame := {"type": "event", "event": ev}
	RS.nivek_relay._on_message(JSON.stringify(frame).to_utf8_buffer())
	return seq


func _eventsub(type: String, body: Dictionary) -> void:
	RS.twitcher.on_event(type, body)


func _reward_body(title: String, user_input: String = "") -> Dictionary:
	return {
		"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser",
		"user_input": user_input, "status": "unfulfilled",
		"reward": {"title": title, "cost": 1, "prompt": ""},
	}


## A known user so RSUserMng lookups never fall through to the Twitch API.
func _inject_smoke_user() -> RSUser:
	var user := RSUser.new()
	user.user_id = SMOKE_USER_ID
	user.username = SMOKE_USER
	user.display_name = "RsoSmokeUser"
	RS.user_mng.known[SMOKE_USER_ID] = user
	RS.user_mng.username_to_user_id[SMOKE_USER] = SMOKE_USER_ID
	return user


# ================================ tests =======================================
func _run() -> void:
	# --- boot ---
	_begin()
	var started := [false]
	RS.all_started.connect(func(): started[0] = true, CONNECT_ONE_SHOT)
	# _run is deferred from _ready, which runs before RS.start_everything() resumes,
	# so all_started cannot have fired yet.
	var booted: bool = await _until(func(): return started[0], BOOT_TIMEOUT_S)
	if not booted:
		_report("boot", false, "RS.all_started not emitted within %.0f s" % BOOT_TIMEOUT_S)
		_finish()
		return
	await _physics_frames(2)
	var relay_off: bool = not RS.nivek_relay.is_enabled()
	var twitch_off: bool = not RS.twitcher.is_connected_to_twitch
	_report("boot", relay_off and twitch_off and RS.cheer_source() == RS.twitcher,
		"relay_enabled=%s twitch_connected=%s cheer_source=%s" % [not relay_off, not twitch_off, RS.cheer_source().name])
	var user := _inject_smoke_user()
	# The viewer thanks banner (RSThanks, on by default) stays off for the checks
	# that predate it, so they run exactly as before; the thanks_* checks at the
	# end turn it on themselves.
	RS.settings.thanks_enabled = false
	# Same for the group goal bar (RSGoalBar): the goal_bar_* checks at the very
	# end turn it on themselves. No goal frame is sent before them anyway.
	RS.settings.goal_bar_enabled = false
	# And the goal unlock effects / thanks (RSGoalUnlock): the goal_unlock_*
	# checks at the very end turn them on themselves.
	RS.settings.goal_unlock_effects_enabled = false
	RS.settings.goal_unlock_thanks_enabled = false

	await _test_config_window()
	await _test_config_twitch_button()
	await _test_discord_url_config()
	await _test_config_obs_drawer()
	await _test_config_obs_names_drawer()
	await _test_config_twitch_credentials_drawer()
	# Zero hand-editing (M3 Task 2): before config_shown_once, so its drawer
	# toggles and connect results are covered by it too.
	await _test_twitch_zero_setup()
	# PR #74 low: a stalled signed-in user lookup times out (also before
	# config_shown_once, which then covers its connect result).
	await _test_twitch_user_lookup_timeout()
	_test_discord_url_old_settings()
	# Before config_shown_once, so it also covers the slider moves.
	await _test_effects_volume_config()
	# Before config_shown_once too: the preview sound adds nothing to the window.
	await _test_effects_volume_preview()
	_test_effects_volume_tts()
	# M5 Task 2: the custom media drawer (agreement gate, add / remove); before
	# config_shown_once, so its drawer toggles and list changes are covered too.
	# It restores RS.settings and RS.custom_media, so the M5 Task 1 checks below
	# still see the defaults.
	await _test_config_custom_media_drawer()
	# The five tabs: every tab shown and every drawer toggled on the shown
	# window, one setting per tab persisted, the preview timer cancelled on
	# hide; before config_shown_once, which then covers all of it.
	await _test_config_tabs()
	# The Interactions tab's three sections (Power-ups, Effects, Channel
	# Extras): captions, order, defaults, toggles write their settings; before
	# config_shown_once, which then covers it.
	await _test_config_interactions_sections()
	# Opt-in diagnostics (Advanced tab): with Share diagnostics off neither the
	# button nor a direct call sends anything; on, the button sends one
	# sanitized report to a loopback stub. Before config_shown_once, which then
	# covers it.
	await _test_config_diagnostics()
	# Equal tab bar gaps on the shown window (no resize: config_shown_once
	# covers it).
	await _test_config_tab_spacing()
	# The Connect button's tooltip names the signed-in channel.
	_test_config_twitch_channel_tooltip()
	# After the Twitch button and Discord field checks, so it also covers their
	# connect results and edits: the shown window must not have been resized at all.
	_test_config_shown_once()
	# After config_shown_once (it resizes the shown window on purpose, as a
	# user's drag would, and restores it): the height is locked, the width is not.
	await _test_config_height_lock()
	await _test_settings_autosave()
	_test_settings_tmp_fallback()
	await _test_settings_tmp_fallback_only()
	_test_settings_retired_max_messages()
	_test_settings_retired_shut_down_stream_reward()
	_test_settings_turn_stream_off_migration()
	_test_settings_cut_off_detection()
	_test_settings_recovery_backup()
	_test_settings_unknown_keys_kept()
	_test_settings_interactions_defaults()
	_test_settings_share_diagnostics_default()
	_test_diagnostics_endpoint()
	_test_diagnostics_sanitize()
	_test_diagnostics_name_boundaries()
	_test_thanks_position_spelling()
	_test_settings_obs_port_invalid()
	# M5 Task 1: local custom media store (scratch settings and folders; the
	# config window is not touched).
	_test_custom_media_agreement_gate()
	await _test_custom_media_formats_load()
	_test_custom_media_unsupported()
	_test_custom_media_path_guard()
	_test_custom_media_persist_remove()
	# #77 low: a failed settings save is reported and rolled back.
	await _test_custom_media_persist_failure()
	# Custom media follows the data folder; the old user://custom_media/ is
	# migrated (scratch folders); large copies run in the background.
	_test_custom_media_root_follows_data_dir()
	_test_custom_media_migration_move()
	_test_custom_media_migration_collision()
	_test_custom_media_migration_interrupted()
	_test_custom_media_migration_rerun()
	_test_custom_media_migration_fallback()
	await _test_custom_media_migration_background()
	await _test_custom_media_async_import()
	await _test_config_warning_band()
	_test_config_top_edge()
	_test_config_opaque()
	_test_main_window_hold_policy()
	# --- startup rule: nothing above pressed "Save & Start Overlay", so nothing
	# is started here. Must run before anything else starts the overlay; it ends
	# with the overlay started (through the primary button). ---
	await _test_startup_start()
	# Right after Start: the startup report was skipped (toggle off), then sent
	# once with it on.
	await _test_diagnostics_startup()
	# Toggle on but no device token: the button and the startup report send
	# nothing and the status asks to pair.
	await _test_diagnostics_no_token()
	# Known names that are path / key words ("home", "secret", ...) never undo
	# the patterns (the CI leak), empty logs send nothing, and 401 / 413 / 429
	# answers get their own status.
	await _test_diagnostics_word_names()
	await _test_diagnostics_no_logs()
	await _test_diagnostics_http_status()
	await _test_relay_only_start()
	# The slider's release preview with the config reopened mid-stream.
	await _test_effects_volume_preview_mid_stream()
	# PR #74 low: a client ID change mid-stream keeps the live sign-in.
	await _test_twitch_client_id_mid_stream()
	# #76 low: a failed marker write keeps the pending reset for the next save.
	_test_sign_in_reset_marker_retry()
	await _test_overlay_mode()
	await _test_panels()
	_test_chat_panel_removed()
	await _test_eventsub_parse()

	# --- Kevin's channel extras: off by default, gated triggers must stay silent ---
	await _test_kevin_extras_off()
	# --- M4: the public Extension Bits catalog works with the extras off; Kevin's
	# extras stay gated; Turn Stream Off has no Extension SKU ---
	await _test_extension_catalog_extras_off()
	# --- M2: Kevin's channel-specific chat commands and hardcoded OBS actions
	# are silent with the extras off and work with them on; generic commands
	# work with them off ---
	await _test_kevin_chat_commands_gated()
	await _test_obs_names_configurable()
	await _test_kevin_extras_generic_commands()
	# --- Chat commands come from nivek as live `command` frames (issue #108);
	# the same commands in the chat Twitcher reads run nothing ---
	await _test_relay_commands_dispatch()
	_test_relay_commands_ignored()
	await _test_relay_commands_no_double_fire()
	# --- Interactions toggles: each of the six blocks its triggers when off and
	# allows them when on; the two Power-ups are not Kevin extras ---
	await _test_interactions_toggles()

	# --- physics effects ---
	# Generic effects run with kevin_channel_extras still off.
	await _test_menu_beans()
	await _test_reward_beans()
	await _test_fake_beans()
	await _test_reward_cheer()
	await _test_reward_hydration()
	await _test_hydration_stop()
	# The generic Extension SKU catalog needs no extras: run test_beans with them off.
	await _test_relay_extension_beans()
	# From here on the Kevin-specific triggers are under test (Beer Nye!, smoke
	# chirp), so turn the extras on. The "jumpscare" / "A mullion beanz"
	# Power-ups (and the jumpscare_woman SKU) have their own toggles now (default
	# off, not Kevin extras): turn those on too for the checks below.
	RS.settings.kevin_channel_extras = true
	RS.settings.jumpscare_enabled = true
	RS.settings.mullion_beanz_power_up_enabled = true
	await _test_relay_cursor()
	await _test_paid_dedupe()
	await _test_relay_cursor_skip()
	await _test_relay_cursor_ahead()
	await _test_relay_cursor_tmp()
	await _test_paid_dedupe_cheer()
	# Channel-point redemptions through the relay (#80 step 1).
	await _test_relay_redemption()
	# Follows through the relay (#80, next step); relay subs and raids counted
	# once against Twitcher's copies.
	await _test_relay_follow()
	# Relay / Twitcher ownership of follows from the ready frame's
	# enabled_subscription_types (nivek PR #315; older nivek omits it).
	await _test_relay_follow_gating()
	# Live `subscriptions` frames (revoke / enable channel.follow mid-stream).
	await _test_relay_subscriptions_frame()
	# Cross-source dedupe and handover of follows around an ownership switch.
	await _test_relay_follow_handover()
	# Follows keyed by followed_at: two follows by one user never pair.
	await _test_relay_follow_key()
	# The streamer's identity from nivek's ready frame fills only a blank
	# broadcaster_id / broadcaster_name (device token only, no Twitcher).
	await _test_relay_identity()
	# All seven kinds through the relay without Twitcher; subs, gift batches,
	# resubs and raids routed once across both sources, repeats still shown.
	await _test_relay_sub_raid()
	# Slot machine widget (relay kind "slots"); generic, extras on or off.
	await _test_slots_result("slots_win", "win", ["star", "star", "star"])
	await _test_slots_result("slots_lose", "lose", ["cherry", "bell", "bar"])
	await _test_slots_jackpot_tiers()
	await _test_slots_sound_settings()
	await _test_slots_spin_duration()
	await _test_slots_dedupe()
	await _test_slots_stale()
	await _test_slots_queue()
	await _test_slots_disabled()
	await _test_slots_malformed()
	await _test_slots_cursor()
	# Roulette wheel widget (relay kind "roulette"); generic, extras on or off.
	await _test_roulette_lands()
	await _test_roulette_dedupe()
	await _test_roulette_queue()
	await _test_roulette_stale()
	await _test_roulette_disabled()
	await _test_roulette_malformed()
	await _test_relay_unknown_kinds()
	var zero_g_started: bool = await _test_zero_g_start()
	await _test_shake()
	await _test_menu_laser()
	await _test_reward_grenade()
	await _test_menu_grenade()

	# --- non-physics effects ---
	await _test_jumpscare_power_up()
	await _test_jumpscare_extension()
	await _test_paid_jumpscare_queue()
	await _test_effect_cooldown()
	await _test_effect_fifo_policy()
	await _test_paid_over_cap_kept()
	# Paid ledger (RSPaidLedger): seen ids saved before the effect runs, waiting
	# scares saved and restored across a restart.
	await _test_paid_ledger_file()
	await _test_paid_ledger_bad_preserved()
	await _test_paid_ledger_save_blocked()
	await _test_paid_ledger_restart()
	await _test_effect_queue_watchdog()
	await _test_watchdog_abort_jumpscare()
	await _test_paid_cooldown_refused()
	await _test_sfx_commands()
	await _test_discord_command()
	await _test_beer_nye()
	# M5 Task 2: custom media playback (Effects bus audio, overlay video, reward
	# title trigger, clean refusals).
	await _test_custom_media_playback()
	# #78 lows: a no-frame video falls back cleanly; a file picked after the
	# config window closed is not imported.
	await _test_custom_media_no_frame()
	await _test_custom_media_pick_hidden()
	await _test_chat_notification(user)
	await _test_names_toggle_off()
	await _test_eventsub_events_dispatch()
	await _test_event_alerts()
	await _test_event_alerts_gift_bomb()
	await _test_follow_alert_logging()
	await _test_audio_buses(user)
	await _test_alert_stop_streaming()
	await _test_turn_stream_off()
	await _test_obs_custom_names_fake_obs()
	await _test_summary_start()
	await _test_summary_cheer_dedupe()
	await _test_user_list_no_summary()
	await _test_user_list_sort_fallback()

	if zero_g_started:
		await _test_zero_g_restored()
	await _test_menu_nuke()

	# --- viewer thanks banner (RSThanks); last, so its cheer name bodies and
	# banners can't touch the checks above ---
	await _test_thanks_banner()
	await _test_thanks_queue()
	await _test_thanks_paid_hooks()
	await _test_thanks_slots()
	await _test_thanks_redemptions()
	await _test_thanks_free_throttle()
	await _test_thanks_settings()

	# --- group goal bar (RSGoalBar, relay kinds "goal" / "goal_unlocked"); after
	# everything else, so its frames and bar can't touch the checks above ---
	await _test_goal_bar_frames()
	await _test_goal_bar_unlock()
	await _test_goal_bar_replay_seq0()
	await _test_goal_bar_settings()
	await _test_goal_bar_stale_replay()

	# --- goal unlock effects and thanks (RSGoalUnlock); last, after the goal bar
	# checks, since they need the bar on and run physics effects ---
	await _test_goal_unlock_chaos()
	await _test_goal_unlock_chaos_stop()
	await _test_goal_unlock_chaos_cap()
	await _test_goal_unlock_chaos_cleanup()
	await _test_goal_unlock_generic()
	await _test_goal_unlock_thanks()
	await _test_goal_unlock_settings()
	# Issue #59: the completed bar clears after the unlock effect, a new goal
	# gets a fresh bar, reconnect / replay never bring the completed bar back.
	await _test_goal_bar_clear_on_unlock()
	# Review lows of #63/#64: hold cap fits RSGoalUnlock's full queue, two
	# unlocks back to back, replayed unlocks of goals this run never saw.
	_test_goal_bar_hold_cap()
	await _test_goal_bar_queued_unlock()
	await _test_goal_bar_replay_unseen_unlocked()
	# One-and-done goals: the completed bar fades out slowly, never re-arms, and
	# the next goal's bar is fully opaque.
	await _test_goal_bar_fade_out()

	# Last: every sound player the whole run spawned (slots, roulette, cheer,
	# grenades, chat notifications, chaos, ...) was on its bus.
	await _test_audio_buses_runtime()

	_finish()


func _test_config_window() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var shown: bool = wc.visible
	# The relay status is the device token field's tooltip (no label under it).
	var relay_text: String = wc.ln_device_token.tooltip_text
	var twitch_text: String = wc.btn_connect_twitch.text
	# Toggles write straight into RS.settings.
	wc._on_ck_chat_notifications_toggled(false)
	var notif_off: bool = RS.settings.chat_notifications_enabled == false
	wc._on_ck_chat_notifications_toggled(true)
	wc._on_ck_names_on_screen_toggled(false)
	var names_off: bool = RS.settings.names_on_screen_enabled == false
	wc._on_ck_names_on_screen_toggled(true)
	wc._on_ck_event_alerts_toggled(false)
	var alerts_off: bool = RS.settings.event_alerts_enabled == false
	wc._on_ck_event_alerts_toggled(true)
	# Kevin channel extras: off on a clean data dir, and the checkbox drives it.
	var extras_default_off: bool = RS.settings.kevin_channel_extras == false \
		and not wc.ck_kevin_channel_extras.button_pressed
	wc._on_ck_kevin_channel_extras_toggled(true)
	var extras_on: bool = RS.settings.kevin_channel_extras == true
	wc._on_ck_kevin_channel_extras_toggled(false)
	var extras_toggle: bool = extras_default_off and extras_on and RS.settings.kevin_channel_extras == false
	# Device token applied (Enter in the field) with an empty token, before the
	# overlay is started: saves settings (to the throwaway data dir) and neither
	# starts the relay nor binds the cheer consumers (they bind at Start, see
	# startup_after_start).
	wc.ln_device_token.text = ""
	wc.apply_device_token()
	await _physics_frames(2)
	var still_off: bool = not RS.nivek_relay.is_enabled() and not RS.nivek_relay.started
	var cheer_bound: bool = RS.cheer_source() == RS.twitcher \
		and not RS.twitcher.cheered.is_connected(RS.custom.on_cheered) \
		and not RS.nivek_relay.cheered.is_connected(RS.custom.on_cheered)
	var saved: bool = FileAccess.file_exists(RSSettings.get_settings_filepath())
	var ok: bool = shown and relay_text.begins_with("No device token") and twitch_text == RSWinConfig.TWITCH_CONNECT_TEXT \
		and notif_off and names_off and alerts_off and extras_toggle and still_off and cheer_bound and saved
	_report("config_window", ok, "shown_at_boot=%s relay_tooltip='%s' twitch_button='%s' toggles=%s/%s/%s kevin_extras_default_off+toggle=%s relay_not_started=%s cheer_source_twitcher_unbound=%s settings_saved=%s" % [
		shown, relay_text.left(40), twitch_text, notif_off, names_off, alerts_off, extras_toggle, still_off, cheer_bound, saved])


## "Discord invite" field in the config window (RSSettings.discord_url), on the
## shown window before Start: on a clean data dir it holds the default link;
## Enter (apply_discord_url) trims and saves it to settings.tres (re-read from
## disk: the new value next to the other saved values), blank is saved as blank,
## an unsaved edit is dropped by discard_unsaved (X while running) and taken by
## the primary button's save (save_and_start's _take_discord_url). The field
## sits in the two-column gc_media_fields grid on the Media & Chat tab (caption
## "Discord invite" left of it); the device token keeps its own gc_fields grid
## on the Start tab. The window never changes size while any of this happens
## (same size, same natural_height, no recorded shown resize; config_shown_once
## checks the whole run too), and the grids' minimum width fits the window.
## Detail prints the grid height.
func _test_discord_url_config() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	var path := RSSettings.get_settings_filepath()
	await _physics_frames(2)
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()
	var shown: bool = wc.visible
	var default_ok: bool = s.discord_url == RSSettings.DISCORD_URL_DEFAULT \
		and wc.ln_discord_url.text == RSSettings.DISCORD_URL_DEFAULT
	# Layout: each field in a two-column grid (caption to its left): the
	# Discord invite on the Media & Chat tab, the device token on the Start tab.
	var gc := wc.gc_media_fields
	var gc_tok := wc.vb_start.get_node_or_null(^"gc_fields") as GridContainer
	var in_grid: bool = gc != null and gc.columns == 2 and gc.get_parent() == wc.vb_media \
		and wc.ln_discord_url.get_parent() == gc and gc.get_child(1) == wc.ln_discord_url \
		and gc_tok != null and gc_tok.columns == 2 and wc.ln_device_token.get_parent() == gc_tok \
		and gc_tok.get_child(1) == wc.ln_device_token \
		and wc.tab_index_of(wc.ln_discord_url) == RSWinConfig.TAB_MEDIA \
		and wc.tab_index_of(wc.ln_device_token) == RSWinConfig.TAB_START
	var grid_h: float = gc.get_combined_minimum_size().y if gc != null else -1.0
	var fits_w: bool = wc.content_min_width() <= wc.scroll_viewport_width()

	# Enter: trimmed and saved.
	const URL := "https://discord.gg/smokeTest"
	var saves0: int = RS.loader.settings_saves_ok
	wc.ln_discord_url.text = "  %s  " % URL
	wc.ln_discord_url.text_submitted.emit(wc.ln_discord_url.text)
	await _physics_frames(2)
	var disk: RSSettings = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var saved_ok: bool = s.discord_url == URL and wc.ln_discord_url.text == URL \
		and RS.loader.settings_saves_ok == saves0 + 1 and disk != null and disk.discord_url == URL \
		and disk.nivek_device_token == s.nivek_device_token and disk.cheer_reward_title == s.cheer_reward_title \
		and disk.kevin_channel_extras == s.kevin_channel_extras and disk.thanks_min_bits == s.thanks_min_bits \
		and disk.event_alerts_enabled == s.event_alerts_enabled
	disk = null
	# Blank is kept as blank (turns !discord off), on disk too.
	wc.ln_discord_url.text = "   "
	wc.apply_discord_url()
	disk = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var blank_ok: bool = s.discord_url == "" and wc.ln_discord_url.text == "" and disk != null and disk.discord_url == ""
	disk = null
	# Unsaved edit: discard_unsaved drops it; _take_discord_url (the primary
	# button's save) takes it.
	wc.ln_discord_url.text = "https://discord.gg/unsaved"
	wc.discard_unsaved()
	var discard_ok: bool = wc.ln_discord_url.text == "" and s.discord_url == ""
	wc.ln_discord_url.text = " %s " % URL
	var taken: bool = wc._take_discord_url()
	var take_ok: bool = taken and s.discord_url == URL and not wc._take_discord_url()
	# Back to the default, saved.
	wc.ln_discord_url.text = RSSettings.DISCORD_URL_DEFAULT
	wc.apply_discord_url()
	await _physics_frames(2)
	var restored: bool = s.discord_url == RSSettings.DISCORD_URL_DEFAULT
	var same_size: bool = wc.size == size0 and wc.natural_height == natural0 \
		and _config_resized_shown.size() == resizes0
	_report("discord_url_config", shown and default_ok and in_grid and fits_w and saved_ok and blank_ok \
			and discard_ok and take_ok and restored and same_size,
		"shown=%s default=%s in_grid=%s fits_width=%s saved_trimmed+others_kept=%s blank_saved=%s discard=%s take=%s restored=%s same_size=%s(%s -> %s natural %d -> %d shown_resizes +%d) grid_h=%.2f" % [
		shown, default_ok, in_grid, fits_w, saved_ok, blank_ok, discard_ok, take_ok, restored, same_size,
		size0, wc.size, natural0, wc.natural_height, _config_resized_shown.size() - resizes0, grid_h])


## A settings.tres written before discord_url existed (no key for it) loads with
## every value it holds and discord_url at the default; saved and re-read, it
## keeps them all and the new value. Uses a probe file in the smoke data dir,
## not RS.settings (the real boot path is upgrade_preserve, tests/run_upgrade.sh).
func _test_discord_url_old_settings() -> void:
	_begin()
	const NAME := "discord_url_old_settings"
	var probe := RSSettings.get_settings_filepath().get_base_dir().path_join("discord_old_settings_probe.tres")
	if not _in_smoke_dir(probe):
		_report(NAME, false, "probe path not in the smoke data dir: %s" % probe)
		return
	var text := "\n".join([
		'[gd_resource type="Resource" script_class="RSSettings" format=3]',
		'',
		'[ext_resource type="Script" path="res://classes/RSSettings.gd" id="1_rsset"]',
		'',
		'[resource]',
		'script = ExtResource("1_rsset")',
		'kevin_channel_extras = true',
		'cheer_reward_title = "Old Cheer"',
		'thanks_min_bits = 12',
		'nivek_device_token = "smoke-old-token-not-real"',
		'broadcaster_name = "smoke_old_broadcaster"',
		'redirect_port = 7171',
		'',
	])
	var f := FileAccess.open(probe, FileAccess.WRITE)
	var written: bool = f != null
	if f != null:
		f.store_string(text)
		f.close()
	var no_key: bool = written and not FileAccess.get_file_as_string(probe).contains("discord_url")
	var check := func(r: RSSettings) -> bool:
		return r != null and r.kevin_channel_extras == true and r.cheer_reward_title == "Old Cheer" \
			and r.thanks_min_bits == 12 and r.nivek_device_token == "smoke-old-token-not-real" \
			and r.broadcaster_name == "smoke_old_broadcaster" and r.redirect_port == 7171
	var old: RSSettings = ResourceLoader.load(probe, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var loaded_ok: bool = check.call(old) and old.discord_url == RSSettings.DISCORD_URL_DEFAULT
	var resaved_ok := false
	if old != null:
		old.discord_url = "https://discord.gg/smokeOld"
		var saved: bool = ResourceSaver.save(old, probe) == OK
		var again: RSSettings = ResourceLoader.load(probe, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
		resaved_ok = saved and check.call(again) and again.discord_url == "https://discord.gg/smokeOld"
	old = null
	var removed: bool = DirAccess.remove_absolute(probe) == OK
	_report(NAME, written and no_key and loaded_ok and resaved_ok and removed,
		"written_without_key=%s loaded_all+default=%s resaved_all+new=%s probe_removed=%s" % [
		written and no_key, loaded_ok, resaved_ok, removed])


## "Effects volume" slider (RSWinConfig.sl_effects_volume -> RSSfx), on the
## shown config window before Start: the row "Effects volume" + slider 0..100 +
## "NN%" readout is in the window at 100 % on a clean data dir; moving it to
## 50 %, 0 % and back to 100 % sets RS.settings.effects_volume_percent and the
## Effects bus at once (50 % = linear 0.5 = about -6 dB, 0 % = muted at
## RSSfx.SILENT_DB, never linear_to_db(0) = -inf, 100 % = 0 dB), while the
## Notifications bus and Master never change. The change goes through the
## debounced autosave into settings.tres next to the other values. The window
## never changes size and no Control moves (config_shown_once checks the whole
## run too). Both buses exist and send to Master; the old runtime "SFX" bus is gone.
func _test_effects_volume_config() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	var path := RSSettings.get_settings_filepath()
	await _physics_frames(2)
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()
	var rects0 := _config_rects(wc)
	var fx := AudioServer.get_bus_index(RSSfx.EFFECTS_BUS)
	var nt := AudioServer.get_bus_index(RSSfx.NOTIFICATIONS_BUS)
	var buses_ok: bool = fx > 0 and nt > 0 and AudioServer.get_bus_send(fx) == &"Master" \
		and AudioServer.get_bus_send(nt) == &"Master" and AudioServer.get_bus_index(&"SFX") == -1
	if not buses_ok:
		_report("effects_volume_config", false, "buses: effects=%d notifications=%d sfx=%d" % [fx, nt, AudioServer.get_bus_index(&"SFX")])
		return
	var nt_db0: float = AudioServer.get_bus_volume_db(nt)
	var nt_mute0: bool = AudioServer.is_bus_mute(nt)
	var master_db0: float = AudioServer.get_bus_volume_db(0)
	var master_mute0: bool = AudioServer.is_bus_mute(0)

	# The row: caption "Effects volume", the slider, the readout.
	var sl: HSlider = wc.sl_effects_volume
	# The row is on the Start tab (shown at launch).
	var vb: Container = wc.vb_start
	var row := wc.get_node_or_null(^"pnl_config/scr/mrg/vb/tabs/tab_start/vb_start/hb_effects_volume") as HBoxContainer
	var caption: Label = null
	if row != null:
		caption = row.get_node_or_null(^"lb_effects_volume") as Label
	var ui_ok: bool = sl != null and row != null and row.get_parent() == vb and row.is_visible_in_tree() \
		and wc.current_tab_index() == RSWinConfig.TAB_START \
		and sl.get_parent() == row and caption != null and caption.text == "Effects volume" \
		and caption.text == RSWinConfig.EFFECTS_VOLUME_LABEL and wc.lb_effects_volume_value.get_parent() == row \
		and is_equal_approx(sl.min_value, 0.0) and is_equal_approx(sl.max_value, 100.0) and is_equal_approx(sl.step, 1.0)
	if not ui_ok:
		_report("effects_volume_config", false, "slider row missing or wrong: slider=%s row=%s caption='%s'" % [
			sl, row, caption.text if caption != null else "<none>"])
		return
	var default_ok: bool = s.effects_volume_percent == 100 and roundi(sl.value) == 100 \
		and wc.lb_effects_volume_value.text == "100%" and is_equal_approx(AudioServer.get_bus_volume_db(fx), 0.0) \
		and not AudioServer.is_bus_mute(fx)
	var fits_w: bool = wc.content_min_width() <= wc.scroll_viewport_width()

	var steps: PackedStringArray = []
	var steps_ok := true
	for pct: int in [50, 0, 100]:
		sl.value = pct # value_changed, as a drag does
		await _physics_frames(1)
		var db: float = AudioServer.get_bus_volume_db(fx)
		var muted: bool = AudioServer.is_bus_mute(fx)
		var fx_ok: bool
		match pct:
			0: fx_ok = muted and is_equal_approx(db, RSSfx.SILENT_DB) and not is_inf(db)
			50: fx_ok = not muted and absf(db - linear_to_db(0.5)) < 0.01 and absf(db + 6.02) < 0.05
			_: fx_ok = not muted and is_equal_approx(db, 0.0)
		var nt_ok: bool = is_equal_approx(AudioServer.get_bus_volume_db(nt), nt_db0) and AudioServer.is_bus_mute(nt) == nt_mute0 \
			and is_equal_approx(nt_db0, 0.0) and not nt_mute0
		var master_ok: bool = is_equal_approx(AudioServer.get_bus_volume_db(0), master_db0) and AudioServer.is_bus_mute(0) == master_mute0
		var set_ok: bool = s.effects_volume_percent == pct and RSSfx.effects_volume_percent == pct \
			and wc.lb_effects_volume_value.text == "%d%%" % pct and RS._settings_dirty
		var layout_problem := _rects_problem(rects0, _config_rects(wc))
		var step_ok: bool = fx_ok and nt_ok and master_ok and set_ok and layout_problem.is_empty() and wc.size == size0
		steps_ok = steps_ok and step_ok
		steps.append("%d%%: effects=%.2fdB mute=%s notifications_unchanged=%s master_unchanged=%s setting+readout=%s layout=%s %s" % [
			pct, db, muted, nt_ok, master_ok, set_ok, "same" if layout_problem.is_empty() else layout_problem, "ok" if step_ok else "BAD"])
		if pct == 50:
			# The debounced autosave (as the toggles): flushed now instead of
			# waiting SETTINGS_SAVE_DELAY_S; written next to the other values.
			RS._flush_settings_save()
			var disk: RSSettings = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
			var saved_ok: bool = disk != null and disk.effects_volume_percent == 50 \
				and disk.discord_url == s.discord_url and disk.kevin_channel_extras == s.kevin_channel_extras \
				and disk.event_alerts_enabled == s.event_alerts_enabled and disk.thanks_min_bits == s.thanks_min_bits
			steps_ok = steps_ok and saved_ok
			steps.append("saved_50=%s" % saved_ok)
	RS._flush_settings_save()
	var disk_end: RSSettings = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var restored: bool = s.effects_volume_percent == 100 and disk_end != null and disk_end.effects_volume_percent == 100
	disk_end = null
	var same_size: bool = wc.size == size0 and wc.natural_height == natural0 and _config_resized_shown.size() == resizes0
	_report("effects_volume_config", default_ok and fits_w and steps_ok and restored and same_size,
		"default_100=%s fits_width=%s %s restored_100_on_disk=%s same_size=%s(%s -> %s natural %d -> %d shown_resizes +%d)" % [
		default_ok, fits_w, " | ".join(steps), restored, same_size, size0, wc.size, natural0, wc.natural_height,
		_config_resized_shown.size() - resizes0])


## Release preview of the "Effects volume" slider, on the shown config window
## before Start (first launch): see _effects_volume_preview_problem. The window
## never changes size (config_shown_once covers the whole run too).
func _test_effects_volume_preview() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	await _physics_frames(2)
	var size0: Vector2i = wc.size
	var resizes0: int = _config_resized_shown.size()
	var pre_start: bool = not RS.overlay_active and wc.visible
	var problem: String = await _effects_volume_preview_problem(wc)
	var same_size: bool = wc.size == size0 and _config_resized_shown.size() == resizes0
	_report("effects_volume_preview", pre_start and problem.is_empty() and same_size,
		"pre_start_config_shown=%s same_size=%s %s" % [pre_start, same_size, problem if not problem.is_empty() else "gestures ok"])


## The same release preview with the config window reopened mid-stream (after
## Start); X then returns to the overlay as before.
func _test_effects_volume_preview_mid_stream() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	RS.btn_floating_menu._on_btn_settings_v2_pressed()
	await _physics_frames(2)
	var reopened: bool = RS.overlay_active and wc.visible and wc.btn_primary.text == RSWinConfig.PRIMARY_RETURN_TEXT
	var problem: String = await _effects_volume_preview_problem(wc)
	wc.close_requested.emit()
	await _physics_frames(2)
	var back: bool = not wc.visible and RS.overlay_active
	_report("effects_volume_preview_mid_stream", reopened and problem.is_empty() and back,
		"reopened_mid_stream=%s x_back=%s %s" % [reopened, back, problem if not problem.is_empty() else "gestures ok"])


## Drives the slider's gestures through its own signals (what HSlider emits for
## a mouse drag) and value changes (what keyboard steps do), recording every
## preview (RSWinConfig.effects_volume_previewed) with the Effects bus state at
## that moment. "" when all hold:
## - drag: drag_started, three value changes, then a wait longer than the
##   keyboard settle time: no preview at all while dragging; drag_ended(true):
##   exactly one, at the last value, the Effects bus already at
##   RSSfx.effects_db_for(that value), the setting holds it, played on the
##   Effects bus by a brief (< 1 s) existing sound; nothing more afterwards.
## - keyboard: three quick steps, no drag: no preview until they settle, then
##   exactly one, at the last step.
## - click on the track (value set just before drag_started, release reported
##   as unchanged): exactly one, on release, none from the timer.
## - press and release without a change: none.
## Restores the slider and setting to their value at entry (no preview left
## pending or playing) and flushes the save.
func _effects_volume_preview_problem(wc: RSWinConfig) -> String:
	var sl: HSlider = wc.sl_effects_volume
	var player: AudioStreamPlayer = wc.sfx_effects_volume_preview
	if sl == null or player == null:
		return "slider=%s preview_player=%s" % [sl, player]
	var fx := AudioServer.get_bus_index(RSSfx.EFFECTS_BUS)
	var pct0: int = roundi(sl.value)
	# Earlier checks moved the slider without a drag: drop what they left.
	await _wait(RSWinConfig.EFFECTS_VOLUME_PREVIEW_SETTLE_S + 0.1)
	wc.cancel_effects_volume_preview()
	var plays: Array[Dictionary] = []
	var rec := func(pct: int) -> void:
		plays.append({"pct": pct, "db": AudioServer.get_bus_volume_db(fx), "mute": AudioServer.is_bus_mute(fx),
			"setting": RS.settings.effects_volume_percent, "bus": player.bus, "playing": player.playing})
	wc.effects_volume_previewed.connect(rec)
	var count0: int = wc.effects_volume_preview_count
	var problems: PackedStringArray = []
	var settle := RSWinConfig.EFFECTS_VOLUME_PREVIEW_SETTLE_S + 0.2

	# Brief existing sound on the Effects bus.
	var stream := player.stream
	if stream == null or stream.get_length() <= 0.0 or stream.get_length() >= 1.0 \
			or player.bus != RSSfx.EFFECTS_BUS or not RSWinConfig.EFFECTS_VOLUME_PREVIEW_SFX.begins_with("res://local_res/") \
			or not FileAccess.file_exists(RSWinConfig.EFFECTS_VOLUME_PREVIEW_SFX):
		problems.append("sound: stream=%s length=%s bus=%s" % [stream, stream.get_length() if stream else -1.0, player.bus])

	# Mouse drag.
	sl.drag_started.emit()
	for v: int in [80, 60, 40]:
		sl.value = v
		await _physics_frames(1)
	await _wait(settle)
	if not plays.is_empty() or player.playing:
		problems.append("drag: %d preview(s) while dragging playing=%s" % [plays.size(), player.playing])
	sl.drag_ended.emit(true)
	await _physics_frames(1)
	if plays.size() != 1:
		problems.append("drag release: %d preview(s), want 1" % plays.size())
	else:
		var p: Dictionary = plays[0]
		if p.pct != 40 or p.setting != 40 or p.bus != RSSfx.EFFECTS_BUS or p.mute \
				or absf(p.db - RSSfx.effects_db_for(40)) > 0.01 or absf(p.db - linear_to_db(0.4)) > 0.01:
			problems.append("drag release: %s (want 40%% at %.2f dB)" % [p, RSSfx.effects_db_for(40)])
	await _wait(settle)
	if plays.size() != 1:
		problems.append("after release: %d preview(s), want 1" % plays.size())

	# Keyboard steps (no drag): one preview once they settle.
	plays.clear()
	for v: int in [41, 42, 43]:
		sl.value = v
		await _physics_frames(1)
	var early: int = plays.size()
	await _wait(settle)
	if early != 0 or plays.size() != 1 or plays[0].pct != 43 \
			or absf(plays[0].db - RSSfx.effects_db_for(43)) > 0.01:
		problems.append("keyboard: early=%d plays=%s" % [early, plays])

	# Click on the track: value first, then drag_started, release unchanged.
	plays.clear()
	sl.value = 70
	sl.drag_started.emit()
	await _wait(settle)
	var during: int = plays.size()
	sl.drag_ended.emit(false)
	await _physics_frames(1)
	await _wait(settle)
	if during != 0 or plays.size() != 1 or plays[0].pct != 70 \
			or absf(plays[0].db - RSSfx.effects_db_for(70)) > 0.01:
		problems.append("click_jump: during=%d plays=%s" % [during, plays])

	# Press and release without a change.
	plays.clear()
	sl.drag_started.emit()
	await _physics_frames(1)
	sl.drag_ended.emit(false)
	await _wait(settle)
	if not plays.is_empty():
		problems.append("no_change: %d preview(s)" % plays.size())

	var total: int = wc.effects_volume_preview_count - count0
	if total != 3:
		problems.append("total previews %d, want 3" % total)
	wc.effects_volume_previewed.disconnect(rec)
	sl.value = pct0
	wc.cancel_effects_volume_preview()
	RS._flush_settings_save()
	if RS.settings.effects_volume_percent != pct0 or RSSfx.effects_volume_percent != pct0:
		problems.append("restore: setting=%d bus=%d want %d" % [RS.settings.effects_volume_percent, RSSfx.effects_volume_percent, pct0])
	return " | ".join(problems)


## TTS skips the audio buses, so RSCustom.speak_tts scales the volume it passes
## to DisplayServer.tts_speak (0..100, 100 before the slider existed) with the
## Effects volume, and skips the call at 0 % (no reliance on what 0 means to each
## platform's TTS engine). Captured through RSCustom.tts_hook (nothing spoken).
func _test_effects_volume_tts() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var calls: Array = []
	c.tts_hook = func(_text: String, _voice: String, volume: int, _pitch: float, _rate: float) -> void:
		calls.append(volume)
	var ok := true
	var results: PackedStringArray = []
	for pct: int in [100, 50, 37, 1, 0]:
		RSSfx.set_effects_volume(pct)
		calls.clear()
		var ret: int = c.speak_tts("smoke tts", "smoke-voice", 1.0, 1.0)
		var case_ok: bool
		if pct == 0:
			case_ok = calls.is_empty() and ret == 0
		else:
			case_ok = calls.size() == 1 and calls[0] == pct and ret == pct
		ok = ok and case_ok
		results.append("%d%%->%s" % [pct, "skipped" if calls.is_empty() else str(calls[0])])
	c.tts_hook = Callable()
	RSSfx.set_effects_volume(RS.settings.effects_volume_percent)
	var pure_ok: bool = RSSfx.tts_volume(100) == 100 and RSSfx.tts_volume(50) == 50 and RSSfx.tts_volume(0) == 0 \
		and RSSfx.tts_volume(250) == 100 and RSSfx.tts_volume() == RSSfx.effects_volume_percent
	_report("effects_volume_tts", ok and pure_ok, "%s clamp=%s" % [" ".join(results), pure_ok])


## Notification players: "<scene path>::<node path in that scene>". Every other
## AudioStreamPlayer(2D/3D) / VideoStreamPlayer must be on the Effects bus.
const NOTIFICATION_PLAYERS: Array[String] = [
	"res://instances/pnl_notifications.tscn::sfx_notif",
	"res://instances/msg_notification.tscn::sfx",
	"res://rs_main.tscn::sfx/event_alert",
]
const PLAYER_TYPES: Array[String] = ["AudioStreamPlayer", "AudioStreamPlayer2D", "AudioStreamPlayer3D", "VideoStreamPlayer"]


static func _expected_bus(scene_path: String, node_path: String) -> StringName:
	var p := node_path.trim_prefix("./")
	if p == ".":
		p = ""
	return RSSfx.NOTIFICATIONS_BUS if NOTIFICATION_PLAYERS.has(scene_path + "::" + p) else RSSfx.EFFECTS_BUS


## Expected bus of a live (or instantiated) player, from the scene that owns it.
## Players built in code (no owner scene) belong on Effects.
static func _expected_live_bus(n: Node) -> StringName:
	var o: Node = n.owner
	if o != null and not o.scene_file_path.is_empty():
		return _expected_bus(o.scene_file_path, str(o.get_path_to(n)))
	return RSSfx.EFFECTS_BUS


func _collect_players(n: Node, out: Array[Node]) -> void:
	if RSSfx.is_player(n):
		out.append(n)
	for ch: Node in n.get_children(true):
		_collect_players(ch, out)


## Every .tscn under res:// (not .godot, addons or a .gdignore'd folder) whose
## text names a player type.
func _scenes_with_players(dir: String, out: PackedStringArray) -> void:
	if FileAccess.file_exists(dir.path_join(".gdignore")):
		return
	for sub: String in DirAccess.get_directories_at(dir):
		if sub.begins_with(".") or (dir == "res://" and sub == "addons"):
			continue
		_scenes_with_players(dir.path_join(sub), out)
	for f: String in DirAccess.get_files_at(dir):
		if f.get_extension() != "tscn":
			continue
		var p := dir.path_join(f)
		var text := FileAccess.get_file_as_string(p)
		for t: String in PLAYER_TYPES:
			if text.contains('type="%s"' % t):
				out.append(p)
				break


## Every sound player is on its bus (RSSfx): the three notification players on
## Notifications, everything else on Effects.
## - scenes: every player node in every .tscn (SceneState, nothing instantiated)
##   must set `bus` explicitly to the expected bus;
## - live: every player in the running tree (RS, its panels, the config window,
##   physics scene, ...) right after a chat notification was spawned
##   (msg_notification, a runtime spawn path);
## - spawn paths: RSSfx.make_player / spawn (Effects by default, Notifications
##   when asked), raw AudioStreamPlayer / 2D / 3D / VideoStreamPlayer added to
##   the tree (moved to Effects by RSMain's node_added hook, also from Master and
##   from the old "SFX" bus name; one already on Notifications is kept), and the
##   scenes the overlay instantiates at runtime (grenade, wheel, alert overlay,
##   chat notification, beans-editor entry, users panel) instantiated here.
## - the follow / raid / sub alert sound is its own Notifications player
##   (sfx/event_alert, same sound as sfx/discord, which stays on Effects).
func _test_audio_buses(user: RSUser) -> void:
	_begin()
	var bad: PackedStringArray = []
	var counts := {RSSfx.EFFECTS_BUS: 0, RSSfx.NOTIFICATIONS_BUS: 0}

	# Scenes.
	var scenes: PackedStringArray = []
	_scenes_with_players("res://", scenes)
	var scene_players := 0
	for sp: String in scenes:
		var ps := ResourceLoader.load(sp) as PackedScene
		if ps == null:
			bad.append("%s: not loadable" % sp)
			continue
		var st := ps.get_state()
		var root_name := String(st.get_node_name(0))
		for i in st.get_node_count():
			if not PLAYER_TYPES.has(String(st.get_node_type(i))):
				continue
			scene_players += 1
			# Path relative to the scene root, whether SceneState writes it as
			# "./a/b", "<root>/a/b" or "a/b".
			var np := str(st.get_node_path(i)).trim_prefix("./")
			if np.begins_with(root_name + "/"):
				np = np.substr(root_name.length() + 1)
			var want := _expected_bus(sp, np)
			var got: Variant = null
			for k in st.get_node_property_count(i):
				if st.get_node_property_name(i, k) == &"bus":
					got = st.get_node_property_value(i, k)
			if got == null or StringName(got) != want:
				bad.append("%s::%s bus=%s want %s" % [sp, np, "<not set>" if got == null else str(got), want])

	# Live tree, with a runtime chat notification in it.
	var prev_notif: bool = RS.settings.chat_notifications_enabled
	RS.settings.chat_notifications_enabled = true
	RS.custom.add_notification_scene(user)
	RS.settings.chat_notifications_enabled = prev_notif
	var live: Array[Node] = []
	_collect_players(get_tree().root, live)
	var live_notif: PackedStringArray = []
	for n: Node in live:
		var want := _expected_live_bus(n)
		var got: StringName = n.get(&"bus")
		counts[want] += 1
		if got != want:
			bad.append("live %s bus=%s want %s" % [n.get_path(), got, want])
		elif want == RSSfx.NOTIFICATIONS_BUS:
			live_notif.append("%s::%s" % [n.owner.scene_file_path.get_file(), n.owner.get_path_to(n)])
	# All three notification players were found live (notifications panel, the
	# runtime chat notification, the event alert player).
	var notif_all: bool = live_notif.size() >= NOTIFICATION_PLAYERS.size()
	for key: String in NOTIFICATION_PLAYERS:
		var short := "%s::%s" % [key.get_slice("::", 0).get_file(), key.get_slice("::", 1)]
		if not live_notif.has(short):
			notif_all = false
			bad.append("notification player not found live: %s" % key)
	var ev: AudioStreamPlayer = RS.get_node_or_null(NodePath("sfx/" + RSEventAlerts.EVENT_ALERT_SFX)) as AudioStreamPlayer
	var disc: AudioStreamPlayer = RS.get_node_or_null(^"sfx/discord") as AudioStreamPlayer
	var event_alert_ok: bool = ev != null and disc != null and ev != disc and ev.bus == RSSfx.NOTIFICATIONS_BUS \
		and disc.bus == RSSfx.EFFECTS_BUS and ev.stream != null and ev.stream == disc.stream
	if not event_alert_ok:
		bad.append("event alert player: %s (discord %s)" % [ev, disc])
	var beer_ok: bool = is_instance_valid(RS.custom.video_player) and RS.custom.video_player.bus == RSSfx.EFFECTS_BUS
	if not beer_ok:
		bad.append("Beer Nye video player not on Effects")

	# Spawn paths, under a probe node (freed at the end).
	var probe := Node.new()
	probe.name = AUDIO_PROBE_NAME
	add_child(probe)
	var made := RSSfx.make_player("smoke_make", null)
	probe.add_child(made)
	var made_n := RSSfx.make_player("smoke_make_notif", null, 0.0, RSSfx.NOTIFICATIONS_BUS)
	probe.add_child(made_n)
	var spawned := RSSfx.spawn(probe, "smoke_spawn", null)
	var raw: Array[Node] = [AudioStreamPlayer.new(), AudioStreamPlayer2D.new(), AudioStreamPlayer3D.new(), VideoStreamPlayer.new()]
	var raw_sfx := AudioStreamPlayer.new()
	raw_sfx.bus = &"SFX"
	var raw_notif := AudioStreamPlayer.new()
	raw_notif.bus = RSSfx.NOTIFICATIONS_BUS
	for n: Node in raw:
		probe.add_child(n)
	probe.add_child(raw_sfx)
	probe.add_child(raw_notif)
	var spawn_ok: bool = made.bus == RSSfx.EFFECTS_BUS and made_n.bus == RSSfx.NOTIFICATIONS_BUS \
		and spawned.bus == RSSfx.EFFECTS_BUS and raw_sfx.bus == RSSfx.EFFECTS_BUS and raw_notif.bus == RSSfx.NOTIFICATIONS_BUS
	for n: Node in raw:
		spawn_ok = spawn_ok and n.get(&"bus") == RSSfx.EFFECTS_BUS
	if not spawn_ok:
		bad.append("spawn paths: make=%s make_notif=%s spawn=%s raw=%s raw_sfx=%s raw_notif=%s" % [
			made.bus, made_n.bus, spawned.bus, raw.map(func(n: Node): return str(n.get(&"bus"))), raw_sfx.bus, raw_notif.bus])
	probe.free()

	# Scenes the overlay instantiates at runtime (not added to the tree here).
	var runtime_scenes: Array[String] = [
		"res://instances/objects/granade.tscn", "res://instances/the_wheel_of_random.tscn",
		"res://instances/alert_overlay.tscn", "res://instances/msg_notification.tscn",
		"res://instances/entries/entry_sfx_beans.tscn", "res://instances/pnl_users_mng.tscn",
	]
	var inst_players := 0
	for sp: String in runtime_scenes:
		var ps := ResourceLoader.load(sp) as PackedScene
		var inst: Node = ps.instantiate() if ps != null else null
		if inst == null:
			bad.append("%s: could not instantiate" % sp)
			continue
		var found: Array[Node] = []
		_collect_players(inst, found)
		for n: Node in found:
			inst_players += 1
			var want := _expected_live_bus(n)
			if n.get(&"bus") != want:
				bad.append("instance %s::%s bus=%s want %s" % [sp, inst.get_path_to(n), n.get(&"bus"), want])
		inst.free()

	var ok: bool = bad.is_empty() and scene_players >= 20 and live.size() >= 15 and notif_all and inst_players >= 6
	_report("audio_buses", ok, "scenes=%d scene_players=%d live_players=%d (effects=%d notifications=%d) instanced_players=%d notifications_live=[%s] problems: %s" % [
		scenes.size(), scene_players, live.size(), counts[RSSfx.EFFECTS_BUS], counts[RSSfx.NOTIFICATIONS_BUS], inst_players,
		", ".join(live_notif), "none" if bad.is_empty() else " | ".join(bad)])


## Players spawned inside _test_audio_buses's probe node are test doubles (some
## deliberately on Notifications) and are left out of the run-wide watch.
const AUDIO_PROBE_NAME := &"smoke_audio_probe"
## Players the smoke run must have seen enter the tree at runtime (substring of
## the watch key: owner scene file + "::" + path, or the node name for players
## built in code), so audio_buses_runtime proves the watch reached the runtime
## spawn paths and not only the players already in rs_main.tscn.
const AUDIO_RUNTIME_REQUIRED: Array[String] = [
	"sfx_slots_spin", "sfx_slots_win", "sfx_roulette_spin", "sfx_cheer",
	"granade.tscn::sfx_boom", "msg_notification.tscn::sfx",
]
## Watch key -> how many players with that key entered the tree during the run.
var _audio_runtime_seen: Dictionary = {}
var _audio_runtime_total := 0
var _audio_runtime_bad_count := 0
var _audio_runtime_bad: PackedStringArray = []


static func _audio_key(n: Node) -> String:
	var o: Node = n.owner
	if o != null and not o.scene_file_path.is_empty():
		return "%s::%s" % [o.scene_file_path.get_file(), o.get_path_to(n)]
	return String(n.name)


## SceneTree.node_added (connected in _ready): records every sound player that
## enters the tree and checks its bus one frame later (deferred), so a bus set
## after add_child is seen too. A player freed before the deferred check is
## judged by the bus it entered with (after RSMain's hook ran).
func _on_audio_node_added(n: Node) -> void:
	if not RSSfx.is_player(n):
		return
	var parent := n.get_parent()
	if parent != null and parent.name == AUDIO_PROBE_NAME:
		return
	var key := _audio_key(n)
	_audio_runtime_total += 1
	_audio_runtime_seen[key] = int(_audio_runtime_seen.get(key, 0)) + 1
	_check_audio_player_later.call_deferred(weakref(n), key, _expected_live_bus(n), StringName(n.get(&"bus")))


func _check_audio_player_later(ref: WeakRef, key: String, want: StringName, entered_bus: StringName) -> void:
	var n := ref.get_ref() as Node
	var got: StringName = entered_bus if n == null else StringName(n.get(&"bus"))
	if got == want:
		return
	_audio_runtime_bad_count += 1
	if _audio_runtime_bad.size() < 20:
		_audio_runtime_bad.append("%s bus=%s want %s" % [key, got, want])


## audio_buses_runtime: every AudioStreamPlayer(2D/3D) / VideoStreamPlayer that
## entered the tree during the whole smoke run (slots and roulette spin/win
## players, Cheer! applause, grenade booms, chat notifications, chaos and every
## other effect the run triggers) was on its expected bus (the three notification
## players on Notifications, everything else on Effects), every runtime spawn
## path in AUDIO_RUNTIME_REQUIRED was actually seen, and a final sweep of the
## live tree finds no player on the wrong bus.
func _test_audio_buses_runtime() -> void:
	_begin()
	await _physics_frames(2) # flush the deferred checks
	var missing: PackedStringArray = []
	for r: String in AUDIO_RUNTIME_REQUIRED:
		var hit := false
		for k: String in _audio_runtime_seen:
			if k.contains(r):
				hit = true
				break
		if not hit:
			missing.append(r)
	var sweep_bad: PackedStringArray = []
	var live: Array[Node] = []
	_collect_players(get_tree().root, live)
	for n: Node in live:
		var want := _expected_live_bus(n)
		var got := StringName(n.get(&"bus"))
		if got != want:
			sweep_bad.append("%s bus=%s want %s" % [n.get_path(), got, want])
	var keys: PackedStringArray = []
	for k: String in _audio_runtime_seen:
		keys.append("%s x%d" % [k, _audio_runtime_seen[k]])
	var ok: bool = _audio_runtime_bad_count == 0 and missing.is_empty() and sweep_bad.is_empty()
	_report("audio_buses_runtime", ok, "spawned=%d wrong_bus=%d missing_spawn_paths=[%s] live_sweep=%d wrong=[%s] wrong_spawned=[%s] seen=[%s]" % [
		_audio_runtime_total, _audio_runtime_bad_count, ", ".join(missing), live.size(), " | ".join(sweep_bad),
		" | ".join(_audio_runtime_bad), ", ".join(keys)])


## Global rect of every visible Control under the config panel, by path, plus
## "window" (the window's own rect at 0,0) (config_twitch_button). Hidden
## Controls are left out: containers don't lay them out, so they keep stale
## rects.
func _config_rects(wc: RSWinConfig) -> Dictionary:
	var out := {"window": Rect2(Vector2.ZERO, Vector2(wc.size))}
	var stack: Array[Node] = [wc.get_node(^"pnl_config")]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if n is Control and (n as Control).is_visible_in_tree():
			var c := n as Control
			out[str(wc.get_path_to(c))] = Rect2(c.global_position, c.size)
		stack.append_array(n.get_children())
	return out


## "" when `now` equals `before` (every rect back where it was).
func _rects_problem(before: Dictionary, now: Dictionary) -> String:
	if before.size() != now.size():
		return "control count %d -> %d" % [before.size(), now.size()]
	for k: String in before:
		if not now.has(k):
			return "missing %s" % k
		var b: Rect2 = before[k]
		var n: Rect2 = now[k]
		if not n.position.is_equal_approx(b.position) or not n.size.is_equal_approx(b.size):
			return "%s %s -> %s" % [k, b, n]
	return ""


## True when every channel of `a` and `b` is within `tol`.
static func _color_near(a: Color, b: Color, tol: float = 0.01) -> bool:
	return absf(a.r - b.r) <= tol and absf(a.g - b.g) <= tol and absf(a.b - b.b) <= tol and absf(a.a - b.a) <= tol


## "" when the config window and the Twitch button are laid out as in the
## reference (config_twitch_button): the window still `size0`, the button's
## minimum size still `min0`, every Control's rect as in `before`. Adds the
## window size to `sizes` (every size seen while shown).
func _twitch_layout_problem(wc: RSWinConfig, size0: Vector2i, min0: Vector2, before: Dictionary, sizes: Array) -> String:
	sizes.append(wc.size)
	if wc.size != size0:
		return "window %s -> %s" % [size0, wc.size]
	var m: Vector2 = wc.btn_connect_twitch.get_combined_minimum_size()
	if not m.is_equal_approx(min0):
		return "button minimum size %s -> %s" % [min0, m]
	return _rects_problem(before, _config_rects(wc))


## True when the button has none of the result's font colour overrides.
static func _twitch_no_overrides(btn: Button) -> bool:
	for n: StringName in RSWinConfig.TWITCH_RESULT_COLOR_NAMES:
		if btn.has_theme_color_override(n):
			return false
	return not btn.has_theme_color_override(&"font_disabled_color")


## Steps the connect result that was just shown through its fade
## (config_twitch_button), deterministically: its tween is paused and stepped
## with custom_step, never left to run. At once the button reads `text`
## (exactly, or starting with it and longer when `prefix_only`) in `color`
## (hover/pressed/focus colours too, the disabled colour left to the theme);
## half way the colour is half way to the theme's `theme_font`; at the end the
## button reads `settled` in the theme's colours (no overrides, no tween). The
## layout is checked after every step. Returns what is wrong, one entry per
## failed sub-check.
func _twitch_fade_problems(wc: RSWinConfig, label: String, text: String, prefix_only: bool, color: Color,
		theme_font: Color, settled: String, size0: Vector2i, min0: Vector2, before: Dictionary, sizes: Array) -> PackedStringArray:
	var why: PackedStringArray = []
	var btn: Button = wc.btn_connect_twitch
	var tween: Tween = wc.twitch_result_tween
	if tween == null or not tween.is_valid():
		why.append("%s: no fade tween" % label)
		return why
	tween.pause()
	var shown: String = btn.text
	var text_ok: bool = (shown.begins_with(text) and shown.length() > text.length()) if prefix_only else shown == text
	if not text_ok or not wc.is_twitch_result_showing() or btn.disabled:
		why.append("%s: button '%s' (want '%s%s') showing=%s disabled=%s" % [label, shown, text, "..." if prefix_only else "",
			wc.is_twitch_result_showing(), btn.disabled])
	for n: StringName in RSWinConfig.TWITCH_RESULT_COLOR_NAMES:
		if not _color_near(btn.get_theme_color(n), color):
			why.append("%s: %s %s, want %s" % [label, n, btn.get_theme_color(n).to_html(), color.to_html()])
	if btn.has_theme_color_override(&"font_disabled_color"):
		why.append("%s: disabled colour overridden" % label)
	await _physics_frames(1)
	var p := _twitch_layout_problem(wc, size0, min0, before, sizes)
	if not p.is_empty():
		why.append("%s shown: %s" % [label, p])
	# Half way.
	tween.custom_step(RSWinConfig.TWITCH_RESULT_FADE_S * 0.5)
	await _physics_frames(1)
	var mid: Color = btn.get_theme_color(&"font_color")
	var want_mid: Color = color.lerp(theme_font, 0.5)
	if not _color_near(mid, want_mid, 0.03) or _color_near(mid, color) or _color_near(mid, theme_font) \
			or btn.text != shown or wc.twitch_result_tween != tween:
		why.append("%s mid-fade: colour %s (want %s) text '%s' fade=%.2f" % [label, mid.to_html(), want_mid.to_html(), btn.text, wc.twitch_result_fade])
	p = _twitch_layout_problem(wc, size0, min0, before, sizes)
	if not p.is_empty():
		why.append("%s mid-fade: %s" % [label, p])
	# The end: the tween's callback puts the normal label back.
	tween.custom_step(RSWinConfig.TWITCH_RESULT_FADE_S * 0.5 + 0.1)
	await _physics_frames(1)
	if wc.twitch_result_tween != null or tween.is_running() or wc.is_twitch_result_showing() or btn.text != settled \
			or not _twitch_no_overrides(btn) or not _color_near(btn.get_theme_color(&"font_color"), theme_font):
		why.append("%s settled: button '%s' (want '%s') tween=%s showing=%s overrides_gone=%s colour %s" % [label, btn.text, settled,
			wc.twitch_result_tween, wc.is_twitch_result_showing(), _twitch_no_overrides(btn), btn.get_theme_color(&"font_color").to_html()])
	p = _twitch_layout_problem(wc, size0, min0, before, sizes)
	if not p.is_empty():
		why.append("%s settled: %s" % [label, p])
	return why


## The Twitch button and the connect result shown inside it (no network:
## RSTwitcher's test seams authorize_hook / saved_sign_in_hook stand in for the
## OAuth sign-in and the auth.conf check). Before Start, nothing here starts
## Twitch. Every fade is driven deterministically (tween paused and stepped,
## _twitch_fade_problems).
## - Label: "Connect with Twitcher" with no saved sign-in; "Reconnect with
##   Twitcher" with a saved one at launch (refresh_twitch_button, what start()
##   runs). RSTwitcher.cache_has_sign_in reads a fake cache file (throwaway dir,
##   fake section, no real token).
## - Fixed size: one line, clip_text + ellipsis, a minimum width that fits the
##   longest normal label (twitch_button_min_width). No under-button note or
##   spacer: no lb_twitch_note / sp_twitch_note node or property, no
##   twitch_note_grow / twitch_note_resizes, hs_twitch right under the button.
## - Success: "Connected!" in green, half way through the fade half way to the
##   theme's font colour, then "Reconnect with Twitcher" in the theme's colours.
## - Failure: red "Connect failed: <reason>" (full text in the tooltip), same
##   fade, then "Connect with Twitcher"; with a saved sign-in, "Reconnect with
##   Twitcher".
## - A long error is wider than the button and cut with an ellipsis; the
##   button's minimum size and every rect stay the same.
## - Pressing the button while a result shows drops it: while the sign-in runs
##   the button is disabled, reads its normal label, theme colours.
## - Hidden window: hiding drops the result; none shows while hidden.
## - Throughout, the window keeps its size (sampled after every step and on
##   every size_changed) and every Control under the panel keeps its rect (the
##   button and its neighbouring rows).
## - The old status labels are gone: no lb_twitch_status / lb_relay_status
##   node or property, no node showing their texts.
func _test_config_twitch_button() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var tw: RSTwitcher = RS.twitcher
	var btn: Button = wc.btn_connect_twitch
	await _physics_frames(2)
	var bad: PackedStringArray = []

	# --- label at launch ---
	tw.saved_sign_in_hook = Callable()
	wc.refresh_twitch_button()
	var fresh_ok: bool = not tw.has_saved_sign_in() and btn.text == RSWinConfig.TWITCH_CONNECT_TEXT
	if not fresh_ok:
		bad.append("fresh button '%s'" % btn.text)
	var fake_cache := "user://rso_smoke_sign_in.conf"
	var cfg := ConfigFile.new()
	cfg.set_value("RSO-Smoke", "access_token", "not-a-token")
	cfg.set_value("RSO-Smoke", "expire_date", 1)
	cfg.save(fake_cache)
	var cache_ok: bool = RSTwitcher.cache_has_sign_in(fake_cache, "RSO-Smoke") \
		and not RSTwitcher.cache_has_sign_in(fake_cache, "RSO-Other") \
		and not RSTwitcher.cache_has_sign_in("user://rso_smoke_missing.conf", "RSO-Smoke")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(fake_cache))
	if not cache_ok:
		bad.append("cache_has_sign_in")
	tw.saved_sign_in_hook = func() -> bool: return true
	wc.refresh_twitch_button()
	var saved_ok: bool = btn.text == RSWinConfig.TWITCH_RECONNECT_TEXT
	if not saved_ok:
		bad.append("saved button '%s'" % btn.text)
	tw.saved_sign_in_hook = func() -> bool: return false
	wc.refresh_twitch_button()

	# --- fixed size, no note ---
	var font: Font = btn.get_theme_font(&"font")
	var font_size: int = btn.get_theme_font_size(&"font_size")
	var longest: float = 0.0
	for t: String in [RSWinConfig.TWITCH_CONNECT_TEXT, RSWinConfig.TWITCH_RECONNECT_TEXT, RSWinConfig.TWITCH_RESULT_OK_TEXT]:
		longest = maxf(longest, font.get_string_size(t, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x)
	var fixed_ok: bool = btn.clip_text and btn.text_overrun_behavior == TextServer.OVERRUN_TRIM_ELLIPSIS \
		and btn.autowrap_mode == TextServer.AUTOWRAP_OFF and btn.custom_minimum_size.x >= longest \
		and is_equal_approx(btn.custom_minimum_size.x, float(wc.twitch_button_min_width())) \
		and btn.size.x >= btn.custom_minimum_size.x
	if not fixed_ok:
		bad.append("fixed size: clip=%s overrun=%d autowrap=%d min_w=%.1f (longest label %.1f, want %d) width %.1f" % [
			btn.clip_text, btn.text_overrun_behavior, btn.autowrap_mode, btn.custom_minimum_size.x, longest,
			wc.twitch_button_min_width(), btn.size.x])
	var vb := btn.get_parent() as Container
	var below: Node = vb.get_child(btn.get_index() + 1) if btn.get_index() + 1 < vb.get_child_count() else null
	var no_note: bool = wc.find_child("lb_twitch_note", true, false) == null \
		and wc.find_child("sp_twitch_note", true, false) == null \
		and not ("lb_twitch_note" in wc) and not ("sp_twitch_note" in wc) \
		and not ("twitch_note_grow" in wc) and not ("twitch_note_resizes" in wc) \
		and below != null and below.name == &"hs_twitch"
	if not no_note:
		bad.append("under-button note/spacer left (row below the button: %s)" % (below.name if below != null else "none"))

	# --- reference layout; every window size from here on ---
	await _physics_frames(2)
	var size0: Vector2i = wc.size
	var min0: Vector2 = btn.get_combined_minimum_size()
	var before := _config_rects(wc)
	var sizes: Array = [size0]
	var on_size := func() -> void: sizes.append(wc.size)
	wc.size_changed.connect(on_size)
	var theme_ok: bool = _twitch_no_overrides(btn)
	var theme_font: Color = btn.get_theme_color(&"font_color")
	var theme_disabled: Color = btn.get_theme_color(&"font_disabled_color")
	if not theme_ok:
		bad.append("result colour overrides set before any result")

	# --- stubbed success ---
	tw.authorize_hook = func() -> bool: return true
	await wc._on_btn_connect_twitch_pressed()
	var not_started: bool = not tw.started and not tw.is_connected_to_twitch
	var ok_why: PackedStringArray = await _twitch_fade_problems(wc, "success", RSWinConfig.TWITCH_RESULT_OK_TEXT, false,
		RSWinConfig.TWITCH_RESULT_OK_COLOR, theme_font, RSWinConfig.TWITCH_RECONNECT_TEXT, size0, min0, before, sizes)
	var success_ok: bool = ok_why.is_empty() and not_started
	if not success_ok:
		bad.append("success: started=%s %s" % [not not_started, "; ".join(ok_why)])

	# --- stubbed failure, no saved sign-in ---
	tw.is_authorized = false
	wc.refresh_twitch_button()
	tw.authorize_hook = func() -> bool: return false
	await wc._on_btn_connect_twitch_pressed()
	var err_text: String = btn.text
	var err_tip_ok: bool = btn.tooltip_text.begins_with(err_text) and not tw.last_connect_error.is_empty()
	var err_why: PackedStringArray = await _twitch_fade_problems(wc, "error", RSWinConfig.TWITCH_RESULT_ERROR_PREFIX, true,
		RSWinConfig.TWITCH_RESULT_ERROR_COLOR, theme_font, RSWinConfig.TWITCH_CONNECT_TEXT, size0, min0, before, sizes)
	var error_ok: bool = err_why.is_empty() and err_tip_ok and not btn.tooltip_text.begins_with(RSWinConfig.TWITCH_RESULT_ERROR_PREFIX)
	if not error_ok:
		bad.append("error: tooltip_ok=%s tooltip now '%s' %s" % [err_tip_ok, btn.tooltip_text.left(40), "; ".join(err_why)])

	# --- stubbed failure with a saved sign-in: settles to Reconnect ---
	tw.saved_sign_in_hook = func() -> bool: return true
	await wc._on_btn_connect_twitch_pressed()
	var err_saved_why: PackedStringArray = await _twitch_fade_problems(wc, "error_saved", RSWinConfig.TWITCH_RESULT_ERROR_PREFIX, true,
		RSWinConfig.TWITCH_RESULT_ERROR_COLOR, theme_font, RSWinConfig.TWITCH_RECONNECT_TEXT, size0, min0, before, sizes)
	var error_saved_ok: bool = err_saved_why.is_empty()
	if not error_saved_ok:
		bad.append("error with saved sign-in: %s" % "; ".join(err_saved_why))
	tw.saved_sign_in_hook = func() -> bool: return false

	# --- a long error: cut with an ellipsis, nothing moves ---
	var long_text: String = RSWinConfig.twitch_error_text(
		"the browser window was closed before the Twitch sign-in had finished, please try again")
	wc.show_twitch_result(long_text, false)
	if wc.twitch_result_tween != null:
		wc.twitch_result_tween.pause()
	await _physics_frames(2)
	var long_w: float = font.get_string_size(long_text, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size).x
	var long_layout := _twitch_layout_problem(wc, size0, min0, before, sizes)
	var long_ok: bool = btn.text == long_text and long_w > btn.size.x and long_layout.is_empty() \
		and btn.clip_text and btn.text_overrun_behavior == TextServer.OVERRUN_TRIM_ELLIPSIS
	if not long_ok:
		bad.append("long error: text %.1f px in a %.1f px button, %s" % [long_w, btn.size.x, long_layout])

	# --- pressed while a result shows: disabled, normal label, theme colours ---
	tw.authorize_hook = func() -> bool:
		await get_tree().process_frame
		return true
	wc._on_btn_connect_twitch_pressed() # not awaited: stops in the hook
	var busy_ok: bool = btn.disabled and btn.text == RSWinConfig.TWITCH_CONNECT_TEXT and not wc.is_twitch_result_showing() \
		and wc.twitch_result_tween == null and _twitch_no_overrides(btn) \
		and _color_near(btn.get_theme_color(&"font_disabled_color"), theme_disabled)
	var busy_layout := _twitch_layout_problem(wc, size0, min0, before, sizes)
	var busy_done: bool = await _until(func() -> bool: return not wc._twitch_connecting, 2.0)
	busy_ok = busy_ok and busy_done and busy_layout.is_empty() and not btn.disabled \
		and btn.text == RSWinConfig.TWITCH_RESULT_OK_TEXT
	if not busy_ok:
		bad.append("busy: disabled=%s text '%s' done=%s %s" % [btn.disabled, btn.text, busy_done, busy_layout])
	wc.clear_twitch_result()

	# --- hidden window: hiding drops the result, none shows while hidden ---
	wc.show_twitch_result(RSWinConfig.TWITCH_RESULT_OK_TEXT, true)
	var hide_tween: Tween = wc.twitch_result_tween
	var shown_again: bool = wc.is_twitch_result_showing() and btn.text == RSWinConfig.TWITCH_RESULT_OK_TEXT
	wc.hide()
	var dropped: bool = not wc.is_twitch_result_showing() and wc.twitch_result_tween == null and hide_tween != null \
		and not hide_tween.is_running() and btn.text == RSWinConfig.TWITCH_RECONNECT_TEXT and _twitch_no_overrides(btn)
	wc.show_twitch_result(RSWinConfig.TWITCH_RESULT_OK_TEXT, true)
	var none_hidden: bool = not wc.is_twitch_result_showing() and wc.twitch_result_tween == null and _twitch_no_overrides(btn)
	wc.show()
	await _physics_frames(2)
	var hide_layout := _twitch_layout_problem(wc, size0, min0, before, sizes)
	var hide_ok: bool = shown_again and dropped and none_hidden and wc.visible and hide_layout.is_empty()
	if not hide_ok:
		bad.append("hidden window shown_again=%s dropped=%s none_while_hidden=%s %s" % [shown_again, dropped, none_hidden, hide_layout])

	# --- old labels gone ---
	var old_texts := ["Not connected.", "Signed in. Chat and events connect when the overlay starts.",
		"Connects when the overlay starts.", "Connected.", "Connecting..."]
	var gone: bool = wc.find_child("lb_twitch_status", true, false) == null \
		and wc.find_child("lb_relay_status", true, false) == null \
		and not ("lb_twitch_status" in wc) and not ("lb_relay_status" in wc)
	var stack: Array[Node] = [wc]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		if (n is Label and (n as Label).text in old_texts) or (n is Button and (n as Button).text in old_texts):
			gone = false
			bad.append("old text on %s" % wc.get_path_to(n))
		stack.append_array(n.get_children())
	if not gone:
		bad.append("old labels present")

	# Restore: no seams, not signed in, plain button, no result.
	tw.authorize_hook = Callable()
	tw.saved_sign_in_hook = Callable()
	tw.is_authorized = false
	tw.last_connect_error = ""
	wc.clear_twitch_result()
	wc.refresh_twitch_button()
	await _physics_frames(1)
	var restore_layout := _twitch_layout_problem(wc, size0, min0, before, sizes)
	wc.size_changed.disconnect(on_size)
	var restored: bool = btn.text == RSWinConfig.TWITCH_CONNECT_TEXT and _twitch_no_overrides(btn) and restore_layout.is_empty()
	# Every window size seen while this ran (sampled and size_changed).
	var other_sizes: Array = sizes.filter(func(s: Vector2i) -> bool: return s != size0)
	var size_ok: bool = other_sizes.is_empty()
	if not size_ok:
		bad.append("window sizes other than %s: %s" % [size0, other_sizes])
	var ok: bool = bad.is_empty() and fresh_ok and cache_ok and saved_ok and fixed_ok and no_note and theme_ok \
		and success_ok and error_ok and error_saved_ok and long_ok and busy_ok and hide_ok and gone and restored and size_ok
	_report("config_twitch_button", ok, "fresh=%s cache=%s saved_at_launch=%s fixed_size=%s(min_w %.0f, longest label %.1f) no_note=%s success=%s error=%s('%s') error_saved=%s long_error_clipped=%s(%.0f px in %.0f) busy=%s hidden_window=%s old_labels_gone=%s restored=%s window=%s sizes_seen=%d all_same=%s%s" % [
		fresh_ok, cache_ok, saved_ok, fixed_ok, btn.custom_minimum_size.x, longest, no_note, success_ok, error_ok, err_text,
		error_saved_ok, long_ok, long_w, btn.size.x, busy_ok, hide_ok, gone, restored, size0, sizes.size(), size_ok,
		"" if bad.is_empty() else " | " + "; ".join(bad)])


## A config-window toggle is written to settings.tres (the throwaway one) after
## the debounce, through the temp file + rename, with no quit needed.
func _test_settings_autosave() -> void:
	_begin()
	var path := RSSettings.get_settings_filepath()
	var tmp := path.get_basename() + ".tmp.tres"
	RS.win_config._on_ck_event_alerts_toggled(false)
	var pending: bool = RS._settings_dirty
	# Ends as soon as the debounce fired and saved (save_settings writes the file
	# in the same call), at most 0.5 s after the debounce.
	var saved_by_debounce := func() -> bool: return not RS._settings_dirty and RS._tmr_settings_save.is_stopped()
	await _until(saved_by_debounce, RS.SETTINGS_SAVE_DELAY_S + 0.5)
	var flushed: bool = not RS._settings_dirty
	var written: bool = FileAccess.get_file_as_string(path).contains("event_alerts_enabled = false")
	var no_tmp: bool = not FileAccess.file_exists(tmp)
	# Restore: the in-memory value for the event-alert tests, the file right away.
	RS.win_config._on_ck_event_alerts_toggled(true)
	RS.save_settings()
	var restored: bool = not RS._settings_dirty \
		and not FileAccess.get_file_as_string(path).contains("event_alerts_enabled = false")
	_report("settings_autosave", pending and flushed and written and no_tmp and restored,
		"pending=%s flushed=%s written=%s tmp_removed=%s restored=%s" % [pending, flushed, written, no_tmp, restored])


## An interrupted save can leave only settings.tmp.tres (no settings.tres):
## load_settings() recovers from it. Works on a copy, RS.settings is untouched.
func _test_settings_tmp_fallback() -> void:
	_begin()
	var path := RSSettings.get_settings_filepath()
	var tmp := path.get_basename() + ".tmp.tres"
	RS.save_settings()
	var marker: bool = not RS.settings.kevin_channel_extras
	var copy := RS.settings.duplicate() as RSSettings
	copy.kevin_channel_extras = marker
	var tmp_saved: bool = ResourceSaver.save(copy, tmp) == OK
	var removed: bool = DirAccess.remove_absolute(path) == OK
	var loaded: RSSettings = RS.loader.load_settings(null)
	var recovered: bool = loaded != null and loaded.kevin_channel_extras == marker
	var untouched: bool = RS.settings.kevin_channel_extras != marker
	# Restore: rewrite settings.tres from RS.settings; the rename consumes the tmp.
	RS.save_settings()
	var restored: bool = FileAccess.file_exists(path) and not FileAccess.file_exists(tmp) \
		and not RS._settings_dirty
	_report("settings_tmp_fallback", tmp_saved and removed and recovered and untouched and restored,
		"tmp_saved=%s removed=%s recovered=%s untouched=%s restored=%s" % [tmp_saved, removed, recovered, untouched, restored])


## load_settings() picks between settings.tres and settings.tmp.tres (both in
## the smoke data dir): a main file that loads always wins over any tmp (same
## or newer mtime, or truncated but still loadable), and the tmp is used only
## when the main file is missing or not an RSSettings, and never when it was
## cut off itself (RSSettings.is_cut_off). The tmp is marked by an unusual
## thanks_min_bits (a non-default value, so the saver writes it). The save-side
## rename retry (save_settings) is not covered: making the move fail on purpose
## behaves differently on Linux and Windows.
func _test_settings_tmp_fallback_only() -> void:
	_begin()
	const NAME := "settings_tmp_fallback_only"
	const MARK := 987654
	var path := RSSettings.get_settings_filepath()
	var tmp := path.get_basename() + ".tmp.tres"
	var in_smoke_dir: bool = _in_smoke_dir(path) and _in_smoke_dir(tmp)
	if not in_smoke_dir:
		_report(NAME, false, "settings path not in the smoke data dir: %s" % path)
		return
	var main_differs: bool = RS.settings.thanks_min_bits != MARK
	var copy := RS.settings.duplicate() as RSSettings
	copy.thanks_min_bits = MARK
	var pick := func() -> String:
		var s: RSSettings = RS.loader.load_settings(null)
		if s == null:
			return "null"
		return "tmp" if s.thanks_min_bits == MARK else "main"

	# Main, then a tmp right after it: same (or newer) mtime -> main.
	var main_saved: bool = ResourceSaver.save(RS.settings, path) == OK
	var tmp_saved: bool = ResourceSaver.save(copy, tmp) == OK
	var same_mtime: bool = FileAccess.get_modified_time(tmp) == FileAccess.get_modified_time(path)
	var same: String = pick.call()
	# Tmp rewritten 1.2 s later (mtimes have 1 s resolution): newer -> main.
	await _wait(1.2)
	tmp_saved = tmp_saved and ResourceSaver.save(copy, tmp) == OK
	var tmp_is_newer: bool = FileAccess.get_modified_time(tmp) > FileAccess.get_modified_time(path)
	var newer: String = pick.call()
	# Truncated tmp: cut right after the marker line. Godot's text loader still
	# loads it (the case that used to clobber credentials) -> main.
	var full_text := FileAccess.get_file_as_string(tmp)
	var cut: int = full_text.find("\nthanks_min_bits = %d" % MARK)
	var truncated_written := false
	var truncated_text := ""
	if cut >= 0:
		var line_end: int = full_text.find("\n", cut + 1)
		truncated_text = full_text if line_end < 0 else full_text.substr(0, line_end + 1)
		var f := FileAccess.open(tmp, FileAccess.WRITE)
		if f != null:
			f.store_string(truncated_text)
			f.close()
			truncated_written = true
	var trunc_loaded: Resource = ResourceLoader.load(tmp, "", ResourceLoader.CACHE_MODE_IGNORE)
	# It loads, but RSSettings sees it was cut off (begin marker, no end marker).
	var truncated_loads: bool = truncated_written and trunc_loaded is RSSettings \
		and (trunc_loaded as RSSettings).thanks_min_bits == MARK and (trunc_loaded as RSSettings).is_cut_off()
	trunc_loaded = null
	var truncated: String = pick.call()
	# Main only -> main.
	var tmp_removed: bool = DirAccess.remove_absolute(tmp) == OK
	var main_only: String = pick.call()
	# Main unusable next to a good tmp -> tmp. The main file is a valid resource
	# that is not an RSSettings (a Gradient), so it loads without parse errors
	# but fails the 'is RSSettings' check.
	tmp_saved = tmp_saved and ResourceSaver.save(copy, tmp) == OK
	var cached: bool = ResourceLoader.has_cached(path)
	var not_settings_written: bool = ResourceSaver.save(Gradient.new(), path) == OK
	var main_not_settings: String = pick.call()
	# Main unusable next to a cut-off tmp (RSSettings.is_cut_off) -> neither
	# (null): a cut-off tmp is never used. Then the good tmp is saved back.
	_write_test_file(tmp, truncated_text)
	var main_not_settings_cut_tmp: String = pick.call()
	tmp_saved = tmp_saved and ResourceSaver.save(copy, tmp) == OK
	# Main missing -> tmp.
	var main_removed: bool = DirAccess.remove_absolute(path) == OK
	var tmp_only: String = pick.call()
	var untouched: bool = RS.settings.thanks_min_bits != MARK
	# Restore: rewrite settings.tres from RS.settings; the rename consumes the tmp.
	RS.save_settings()
	var reloaded: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	var restored: bool = FileAccess.file_exists(path) and not FileAccess.file_exists(tmp) \
		and reloaded is RSSettings and (reloaded as RSSettings).thanks_min_bits != MARK
	reloaded = null
	var ok: bool = main_differs and main_saved and tmp_saved and tmp_is_newer and truncated_loads \
		and not_settings_written and tmp_removed and main_removed \
		and same == "main" and newer == "main" and truncated == "main" and main_only == "main" \
		and main_not_settings == "tmp" and main_not_settings_cut_tmp == "null" and tmp_only == "tmp" and untouched and restored
	_report(NAME, ok,
		"same_or_newer_tmp->%s(same_mtime=%s) newer_tmp->%s(newer=%s) truncated_tmp->%s(loads_as_cut_off=%s) main_only->%s main_not_settings->%s(cached=%s) main_not_settings_cut_off_tmp->%s tmp_only->%s saved=%s removed=%s untouched=%s restored=%s settings_in_smoke_dir=%s" % [
		same, same_mtime, newer, tmp_is_newer, truncated, truncated_loads, main_only, main_not_settings, cached,
		main_not_settings_cut_tmp, tmp_only, main_saved and tmp_saved, tmp_removed and main_removed, untouched, restored, in_smoke_dir])


## An old settings.tres still holding the retired max_messages_in_chat (removed
## from RSSettings in M1.5) next to other non-default values: it loads as
## RSSettings with no error or warning logged on the main thread during the
## load, every other value is kept, the property is gone from the script and the
## loaded instance, and a save of it drops the key and keeps the rest (reloaded
## from disk). Temp files in the smoke data dir, removed afterwards; RS.settings
## and settings.tres are not touched. Loaded with ResourceLoader.load and
## CACHE_MODE_IGNORE (the same loader RSLoader.load_settings uses, without its
## cached-path reuse); the real boot path on such a file is covered by
## upgrade_preserve (tests/upgrade_check.gd, retired_key_*).
func _test_settings_retired_max_messages() -> void:
	_check_settings_retired_key("settings_retired_max_messages", "max_messages_in_chat", "100")


## The same for the retired shut_down_stream_reward_enabled (the "Shut down
## stream" channel-point reward toggle, removed: Turn Stream Off is the Bits
## Power-up only), saved on (true) as a build with that toggle wrote it. The
## real boot path on such a file is upgrade_turn_stream_off (the upgrade_v2
## fixture holds it; tests/upgrade_check.gd, retired_key_*).
func _test_settings_retired_shut_down_stream_reward() -> void:
	_check_settings_retired_key("settings_retired_shut_down_stream_reward", "shut_down_stream_reward_enabled", "true")


## One retired settings key `retired` (written as `value_text`), reported as
## check `check_name`. See _test_settings_retired_max_messages.
func _check_settings_retired_key(check_name: String, retired: String, value_text: String) -> void:
	_begin()
	var path := ProjectSettings.globalize_path("user://smoke_%s.tres" % check_name)
	var resaved_path := ProjectSettings.globalize_path("user://smoke_%s_resaved.tres" % check_name)
	if not (_in_smoke_dir(path) and _in_smoke_dir(resaved_path)):
		_report(check_name, false, "temp path not in the smoke data dir: %s" % path)
		return
	# key -> value text, as an old release wrote them (non-default values only).
	var values := {
		"twitch_scopes": 'Array[String](["chat:read", "bits:read"])',
		"app_scale": "1.25",
		"kevin_channel_extras": "true",
		"cheer_reward_title": '"Smoke Retired Cheer"',
		"thanks_position": '"lower_right"',
		"thanks_min_bits": "77",
		"goal_bar_position": '"mid_left"',
		retired: value_text,
		"obs_websocket_port": "4466",
	}
	var text := '[gd_resource type="Resource" script_class="RSSettings" format=3]\n\n' \
		+ '[ext_resource type="Script" uid="uid://dnej81t16ud80" path="res://classes/RSSettings.gd" id="1_rsset"]\n\n' \
		+ '[resource]\nscript = ExtResource("1_rsset")\n'
	for key: String in values:
		text += "%s = %s\n" % [key, values[key]]
	_write_test_file(path, text)
	var written: bool = FileAccess.get_file_as_string(path).contains("\n%s = %s\n" % [retired, value_text])

	_logger.take_all()
	_logger.capture_all = true
	var res: Resource = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE)
	_logger.capture_all = false
	var logged := _logger.take_all()
	var loaded := res as RSSettings
	var is_settings: bool = loaded != null

	var script_props: Dictionary = {}
	var script: Script = RSSettings
	for p: Dictionary in script.get_script_property_list():
		script_props[p.name] = true
	var gone: bool = not script_props.has(retired) and (loaded == null or (not (retired in loaded) and loaded.get(retired) == null))

	var differs := _retired_settings_differs(loaded, values, retired)
	var resaved_ok := false
	var dropped := false
	var differs_after := PackedStringArray(["<not saved>"])
	if is_settings and ResourceSaver.save(loaded, resaved_path) == OK:
		resaved_ok = true
		dropped = not FileAccess.get_file_as_string(resaved_path).contains(retired)
		differs_after = _retired_settings_differs(
			ResourceLoader.load(resaved_path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings, values, retired)
	res = null
	loaded = null
	_remove_test_file(path)
	_remove_test_file(resaved_path)
	var cleaned: bool = not FileAccess.file_exists(path) and not FileAccess.file_exists(resaved_path)
	var ok: bool = written and is_settings and logged.is_empty() and gone and differs.is_empty() \
		and resaved_ok and dropped and differs_after.is_empty() and cleaned
	_report(check_name, ok,
		"written=%s loaded_as_RSSettings=%s logged_on_load=%d%s gone_from_RSSettings=%s differs=[%s] resaved=%s key_dropped_on_save=%s differs_after_save=[%s] cleaned=%s" % [
		written, is_settings, logged.size(), "" if logged.is_empty() else " (first: %s)" % logged[0], gone,
		", ".join(differs), resaved_ok, dropped, ", ".join(differs_after), cleaned])


## Settings key rename (RSSettings.LEGACY_RENAMED_KEYS): a settings.tres written
## before the feature was named "Turn Stream Off" holds the Power-up toggle
## under its old key (LEGACY below). Loaded, its value is in
## turn_stream_off_power_up_enabled (true stays true, nothing reset), the OBS
## fields keep their values, the old key is listed in migrated_keys (the
## retired shut_down_stream_reward_enabled the same file holds is not: it is
## ignored), and a save writes only the new key (reloaded from disk: still
## true) and drops the retired one. A file holding both keys keeps the new key's value, in
## either order; a file with neither loads false with nothing migrated. Temp
## files in the smoke data dir, removed afterwards; RS.settings and
## settings.tres are not touched. The real boot path is upgrade_turn_stream_off
## (tests/run_upgrade.sh).
func _test_settings_turn_stream_off_migration() -> void:
	_begin()
	const NAME := "settings_turn_stream_off_migration"
	const LEGACY := "stream_blackout_bits_enabled"
	const NEW := "turn_stream_off_power_up_enabled"
	var path := ProjectSettings.globalize_path("user://smoke_turn_stream_off_migration.tres")
	var resaved_path := ProjectSettings.globalize_path("user://smoke_turn_stream_off_migration_resaved.tres")
	if not (_in_smoke_dir(path) and _in_smoke_dir(resaved_path)):
		_report(NAME, false, "temp path not in the smoke data dir: %s" % path)
		return
	var header := '[gd_resource type="Resource" script_class="RSSettings" format=3]\n\n' \
		+ '[ext_resource type="Script" uid="uid://dnej81t16ud80" path="res://classes/RSSettings.gd" id="1_rsset"]\n\n' \
		+ '[resource]\nscript = ExtResource("1_rsset")\n'
	var load_text := func(lines: Array) -> RSSettings:
		_write_test_file(path, header + "\n".join(lines) + "\n")
		return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	# Old file: legacy key true, OBS fields and the retired reward toggle set.
	var old: RSSettings = load_text.call([
		'obs_websocket_url = "ws://127.0.0.1"',
		"obs_websocket_port = 4466",
		'obs_websocket_password = "smoke-obs-password-not-real"',
		"%s = true" % LEGACY,
		"shut_down_stream_reward_enabled = true",
		"kevin_channel_extras = true",
	])
	var migrated: bool = old != null and old.turn_stream_off_power_up_enabled == true \
		and old.migrated_keys == PackedStringArray([LEGACY]) and not (LEGACY in old)
	var kept: bool = old != null and old.obs_websocket_url == "ws://127.0.0.1" and old.obs_websocket_port == 4466 \
		and old.obs_websocket_password == "smoke-obs-password-not-real" \
		and old.kevin_channel_extras == true and not ("shut_down_stream_reward_enabled" in old)
	var resaved := false
	if old != null and ResourceSaver.save(old, resaved_path) == OK:
		var text := FileAccess.get_file_as_string(resaved_path)
		var again: RSSettings = ResourceLoader.load(resaved_path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
		resaved = text.contains("%s = true" % NEW) and not text.contains(LEGACY) \
			and not text.contains("shut_down_stream_reward_enabled") \
			and again != null and again.turn_stream_off_power_up_enabled == true and again.migrated_keys.is_empty() \
			and again.obs_websocket_port == 4466
	old = null
	# Both keys: the new one wins, whichever comes first.
	var both_a: RSSettings = load_text.call(["%s = false" % NEW, "%s = true" % LEGACY])
	var both_b: RSSettings = load_text.call(["%s = true" % LEGACY, "%s = false" % NEW])
	var new_wins: bool = both_a != null and both_a.turn_stream_off_power_up_enabled == false \
		and both_b != null and both_b.turn_stream_off_power_up_enabled == false
	both_a = null
	both_b = null
	# Neither key (an install from before the feature): false, nothing migrated.
	var none: RSSettings = load_text.call(["kevin_channel_extras = true"])
	var none_ok: bool = none != null and none.turn_stream_off_power_up_enabled == false and none.migrated_keys.is_empty()
	none = null
	_remove_test_file(path)
	_remove_test_file(resaved_path)
	var cleaned: bool = not FileAccess.file_exists(path) and not FileAccess.file_exists(resaved_path)
	_report(NAME, migrated and kept and resaved and new_wins and none_ok and cleaned,
		"legacy_true_loads_new_true=%s obs_kept_reward_ignored=%s saved_with_new_key_only=%s new_key_wins=%s no_key_loads_false=%s cleaned=%s" % [
		migrated, kept, resaved, new_wins, none_ok, cleaned])


## Settings recovered from settings.tmp.tres next to an unusable settings.tres
## (RSLoader.backup_unusable_settings_before_recovery, called by
## RSMain.load_settings), and backup copies that never leave a partial file
## (RSLoader._backup_settings_copy). On a fresh RSLoader (RS.loader and
## RS.settings are not touched) and a temp "settings.tres" in a folder of the
## smoke data dir, removed afterwards:
## - recovered: a verified "<file>.unreadable-<stamp>" copy, saves not blocked,
##   the original unchanged, no "<file>.partial-*" left; a second call reuses
##   the same copy.
## - copy_fails: the copy cut short halfway (backup_copy_fail_for_test): no
##   backup and no partial file left, the original unchanged, saving blocked
##   (settings_recovery_backup_failed; the expected block error is consumed).
## - stale_partial: a partial file of ours left by an earlier crash is removed
##   by the next backup.
## - missing: no settings file -> nothing to keep, true, no block.
func _test_settings_recovery_backup() -> void:
	_begin()
	const NAME := "settings_recovery_backup"
	var dir := ProjectSettings.globalize_path("user://smoke_recovery_backup")
	if not _in_smoke_dir(dir):
		_report(NAME, false, "temp dir not in the smoke data dir: %s" % dir)
		return
	DirAccess.make_dir_recursive_absolute(dir)
	var main := dir.path_join("settings.tres")
	var main_text := "[gd_resource type=\"Resource\" format=3]\n\n[resource]\nsettings_file_begin = true\nthanks_min_bits = 4321\n"
	var list := func() -> PackedStringArray:
		var out := PackedStringArray()
		var da := DirAccess.open(dir)
		if da != null:
			for f: String in da.get_files():
				out.append(f)
		out.sort()
		return out
	var clear := func() -> void:
		for f: String in list.call():
			DirAccess.remove_absolute(dir.path_join(f))
	var no_partial := func() -> bool:
		for f: String in list.call():
			if f.begins_with("settings.tres.partial-"):
				return false
		return true
	var bad := PackedStringArray()
	clear.call()
	_write_test_file(main, main_text)
	var original := FileAccess.get_file_as_bytes(main)

	# --- recovered ---
	var l1 := RSLoader.new()
	l1.last_load_cut_off = true
	var ok1: bool = l1.backup_unusable_settings_before_recovery(main)
	var backup: String = l1.settings_recovery_backup_path
	var rec_ok: bool = ok1 and not backup.is_empty() and backup.get_file().begins_with("settings.tres.unreadable-") \
		and FileAccess.get_file_as_bytes(backup) == original and FileAccess.get_file_as_bytes(main) == original \
		and not l1.is_settings_save_blocked() and not l1.settings_recovery_backup_failed and no_partial.call() \
		and list.call().size() == 2
	if not rec_ok:
		bad.append("recovered(ok=%s backup=%s blocked=%s files=%s)" % [ok1, backup.get_file(), l1.is_settings_save_blocked(), list.call()])
	var ok1b: bool = l1.backup_unusable_settings_before_recovery(main)
	if not (ok1b and l1.settings_recovery_backup_path == backup and list.call().size() == 2):
		bad.append("reused(ok=%s path=%s files=%s)" % [ok1b, l1.settings_recovery_backup_path.get_file(), list.call()])
	l1.free()

	# --- copy_fails --- (the earlier copy removed, so it is not reused)
	DirAccess.remove_absolute(backup)
	var l2 := RSLoader.new()
	l2.last_load_cut_off = true
	l2.backup_copy_fail_for_test = true
	var ok2: bool = l2.backup_unusable_settings_before_recovery(main)
	var errs := _logger.take()
	var errs_expected := true
	for e: String in errs:
		if not e.contains("Settings saving is blocked"):
			errs_expected = false
	var fail_ok: bool = not ok2 and l2.settings_recovery_backup_path.is_empty() and l2.settings_recovery_backup_failed \
		and l2.is_settings_save_blocked() and list.call() == PackedStringArray(["settings.tres"]) \
		and FileAccess.get_file_as_bytes(main) == original and errs_expected
	if not fail_ok:
		bad.append("copy_fails(ok=%s blocked=%s files=%s errs=%s)" % [ok2, l2.is_settings_save_blocked(), list.call(), errs])
	l2.free()

	# --- stale_partial ---
	var stale := dir.path_join("settings.tres.partial-unreadable-19990101T000000Z")
	_write_test_file(stale, "half")
	var l3 := RSLoader.new()
	var ok3: bool = l3.backup_unusable_settings_before_recovery(main)
	var stale_ok: bool = ok3 and not FileAccess.file_exists(stale) and no_partial.call() \
		and FileAccess.get_file_as_bytes(l3.settings_recovery_backup_path) == original
	if not stale_ok:
		bad.append("stale_partial(ok=%s files=%s)" % [ok3, list.call()])
	l3.free()

	# --- missing ---
	clear.call()
	var l4 := RSLoader.new()
	var ok4: bool = l4.backup_unusable_settings_before_recovery(main)
	if not (ok4 and l4.settings_recovery_backup_path.is_empty() and not l4.is_settings_save_blocked() and list.call().is_empty()):
		bad.append("missing(ok=%s files=%s)" % [ok4, list.call()])
	l4.free()

	clear.call()
	DirAccess.remove_absolute(dir)
	_report(NAME, bad.is_empty() and not DirAccess.dir_exists_absolute(dir),
		"recovered reused copy_fails stale_partial missing bad=[%s] dir_removed=%s" % [", ".join(bad), not DirAccess.dir_exists_absolute(dir)])


## Cut-off detection (RSSettings.is_cut_off, #48). Godot's text loader accepts a
## settings.tres cut off between properties or inside a key name, so every save
## writes settings_file_begin (first) and settings_file_end (last). A file
## ResourceSaver wrote loads as complete in every form a real file can take:
## as saved, with CRLF line endings, without the final newline, both, with
## "; comment" lines, with a key hand-added after the end marker. A file without
## the begin marker (every older release, or a file an older release re-saved,
## which drops both lines) is never called cut off, not even when it is cut
## short itself. Every cut of the saved file after the begin marker that Godot
## loads without logging an error loads as cut off, never as a complete file:
## each line boundary up to the end marker's line (LF and CRLF), and inside the
## key of each line from the one after the begin marker to the end marker's own
## line (half the key, the whole key, the key and its space: Godot's parser
## reads end of file before the "=" as the end of the section, no error). A cut
## after the "=" (inside a value, a string, the end marker's "true") makes
## Godot log a parse error, which this runner counts as a failure, so those
## cuts are checked by upgrade_truncated instead (upgrade_check.gd
## mid_line_cuts, tests/run_upgrade.sh), where engine errors are allowed.
## Temp files in the smoke data dir, removed afterwards; RS.settings and
## settings.tres are not touched. The boot paths are upgrade_truncated and
## upgrade_newer_keys (tests/run_upgrade.sh).
func _test_settings_cut_off_detection() -> void:
	_begin()
	const NAME := "settings_cut_off_detection"
	const MARK_BITS := 4321
	const MARK_ID := "smoke-cut-client-id-not-real"
	var full_path := ProjectSettings.globalize_path("user://smoke_cut_off_full.tres")
	var probe_path := ProjectSettings.globalize_path("user://smoke_cut_off_probe.tres")
	if not (_in_smoke_dir(full_path) and _in_smoke_dir(probe_path)):
		_report(NAME, false, "temp path not in the smoke data dir: %s" % full_path)
		return
	var src := RSSettings.new()
	src.thanks_min_bits = MARK_BITS
	src.kevin_channel_extras = true
	src.cheer_reward_title = "Smoke Cut Cheer"
	src.obs_websocket_port = 4466
	src.client_id = MARK_ID
	src.redirect_port = 7272
	var saved: bool = ResourceSaver.save(src, full_path) == OK
	var text := FileAccess.get_file_as_string(full_path) if saved else ""
	var lines: PackedStringArray = text.split("\n")
	var begin_i: int = lines.find("settings_file_begin = true")
	var end_line := "%s = true" % RSSettings.FILE_END_KEY
	var end_i: int = lines.find(end_line)
	# What the saver wrote: the begin marker right after the script line, the
	# end marker last, a final newline.
	var shape_ok: bool = saved and text.ends_with("\n") and begin_i > 0 and end_i > begin_i \
		and end_i == lines.size() - 2 and lines[begin_i - 1].begins_with("script = ")
	if not shape_ok:
		_remove_test_file(full_path)
		_report(NAME, false, "saved=%s ends_with_newline=%s begin_line=%d end_line=%d lines=%d" % [
			saved, text.ends_with("\n"), begin_i, end_i, lines.size()])
		return
	# "ok" (complete, src's values), "ok_partial" (not cut off, values missing),
	# "cut_off", "unreadable" (did not load) or "other" (not an RSSettings).
	var classify := func(t: String) -> String:
		_write_test_file(probe_path, t)
		var res: Resource = ResourceLoader.load(probe_path, "", ResourceLoader.CACHE_MODE_IGNORE)
		if res == null:
			return "unreadable"
		if not (res is RSSettings):
			return "other"
		var s := res as RSSettings
		if s.is_cut_off():
			return "cut_off"
		return "ok" if s.thanks_min_bits == MARK_BITS and s.client_id == MARK_ID and s.redirect_port == 7272 else "ok_partial"
	# The first k lines, each with its newline.
	var head := func(src_lines: PackedStringArray, k: int) -> String:
		return "\n".join(src_lines.slice(0, k)) + "\n"
	var bad := PackedStringArray()

	# Complete files in every form: "ok".
	var crlf := text.replace("\n", "\r\n")
	var complete := {
		"as_saved": text,
		"crlf": crlf,
		"no_final_newline": text.trim_suffix("\n"),
		"crlf_no_final_newline": crlf.trim_suffix("\r\n"),
		"comments": text.replace("settings_file_begin = true\n", "settings_file_begin = true\n; a hand-written note\n") \
			+ "; a note after the end marker",
		"key_added_after_end": text + "debug_mode = true\n",
	}
	for variant: String in complete:
		var got: String = classify.call(complete[variant])
		if got != "ok":
			bad.append("%s->%s" % [variant, got])
	# Older formats (no markers): never cut off, complete or cut short.
	var legacy_lines := lines.duplicate()
	legacy_lines.remove_at(end_i)
	legacy_lines.remove_at(begin_i)
	var legacy_got: String = classify.call("\n".join(legacy_lines))
	if legacy_got != "ok":
		bad.append("legacy->%s" % legacy_got)
	var legacy_got_crlf: String = classify.call("\n".join(legacy_lines).replace("\n", "\r\n").trim_suffix("\r\n"))
	if legacy_got_crlf != "ok":
		bad.append("legacy_crlf_no_final_newline->%s" % legacy_got_crlf)
	for k in range(begin_i, legacy_lines.size() - 1):
		var got: String = classify.call(head.call(legacy_lines, k))
		if got != "ok" and got != "ok_partial":
			bad.append("legacy_first_%d_lines->%s" % [k, got])
	# Cut at each line boundary between the markers: loads, as cut off.
	var cuts := 0
	for k in range(begin_i + 1, end_i + 1):
		var prefix: String = head.call(lines, k)
		for form: String in ["lf", "crlf"]:
			var got: String = classify.call(prefix if form == "lf" else prefix.replace("\n", "\r\n"))
			cuts += 1
			if got != "cut_off":
				bad.append("first_%d_lines_%s->%s" % [k, form, got])
	# Cut inside the key of each line from the one after the begin marker to
	# the end marker's own line, before the "=" (half the key, the whole key,
	# the key and the space after it): loads without an error, as cut off.
	# Every line there must be a one-line "key = value" property (no value
	# spans lines), so each cut is really inside a key.
	var key_lines := 0
	for k in range(begin_i + 1, end_i + 1):
		var eq: int = lines[k].find(" = ")
		var key: String = lines[k].substr(0, eq) if eq > 0 else ""
		if not key.is_valid_identifier():
			bad.append("line_%d_not_a_key_line" % k)
			continue
		key_lines += 1
		var pieces := PackedStringArray([key, key + " "])
		if key.length() > 1:
			pieces.append(key.substr(0, int(key.length() * 0.5)))
		for piece: String in pieces:
			var got: String = classify.call(head.call(lines, k) + piece)
			cuts += 1
			if got != "cut_off":
				bad.append("first_%d_lines_then_key_cut_%d_chars->%s" % [k, piece.length(), got])
	_remove_test_file(full_path)
	_remove_test_file(probe_path)
	var cleaned: bool = not FileAccess.file_exists(full_path) and not FileAccess.file_exists(probe_path)
	_report(NAME, bad.is_empty() and cleaned and cuts > 10 and key_lines == end_i - begin_i,
		"wrong: [%s] cuts_checked=%d key_lines=%d of %d cleaned=%s" % [", ".join(bad), cuts, key_lines, end_i - begin_i, cleaned])


## Keys a newer version wrote (RSSettings unknown keys, #48): an old-style
## settings.tres (no markers) holding nine keys RSSettings doesn't declare, of
## different types (a string with quotes, a backslash, a newline and non-ASCII
## letters; a typed array; a nested dictionary; int; float; bool; Vector2;
## PackedStringArray; StringName), plus the retired max_messages_in_chat and
## the renamed Turn Stream Off key, loads with no error or warning logged on
## the main thread, lists exactly the nine in file order (not the retired or
## the renamed key), and a save writes each back with the same value (reloaded
## from disk), before the end marker (the last line), drops the retired and the
## renamed key (the new key holds its value); saving the reloaded file again
## gives the same property lines. Temp files in the smoke data dir, removed
## afterwards; RS.settings and settings.tres are not touched. The boot path is
## upgrade_newer_keys (tests/run_upgrade.sh).
func _test_settings_unknown_keys_kept() -> void:
	_begin()
	const NAME := "settings_unknown_keys_kept"
	var path := ProjectSettings.globalize_path("user://smoke_unknown_keys.tres")
	var resaved_path := ProjectSettings.globalize_path("user://smoke_unknown_keys_resaved.tres")
	var resaved2_path := ProjectSettings.globalize_path("user://smoke_unknown_keys_resaved2.tres")
	if not (_in_smoke_dir(path) and _in_smoke_dir(resaved_path) and _in_smoke_dir(resaved2_path)):
		_report(NAME, false, "temp path not in the smoke data dir: %s" % path)
		return
	# key -> value text, as a newer version could write them.
	var newer := {
		"newer_text": r'"quote \" backslash \\ newline\nsecond line ünï"',
		"newer_list": 'Array[String](["a", "b, c"])',
		"newer_map": '{"k": [1, 2.5, "x"], "nested": {"on": true}}',
		"newer_int": "42",
		"newer_float": "0.125",
		"newer_flag": "false",
		"newer_vec": "Vector2(3, 4)",
		"newer_packed": 'PackedStringArray("x", "y")',
		"newer_name": '&"smoke_name"',
	}
	var text := '[gd_resource type="Resource" script_class="RSSettings" format=3]\n\n' \
		+ '[ext_resource type="Script" uid="uid://dnej81t16ud80" path="res://classes/RSSettings.gd" id="1_rsset"]\n\n' \
		+ '[resource]\nscript = ExtResource("1_rsset")\nthanks_min_bits = 55\nmax_messages_in_chat = 100\n'
	for key: String in newer:
		text += "%s = %s\n" % [key, newer[key]]
	text += "stream_blackout_bits_enabled = true\nkevin_channel_extras = true\n"
	_write_test_file(path, text)
	var names := PackedStringArray(newer.keys())
	var values_differ := func(s: RSSettings) -> PackedStringArray:
		var out := PackedStringArray()
		if s == null:
			out.append("<not an RSSettings>")
			return out
		for key: String in newer:
			if var_to_str(s.get(key)) != var_to_str(str_to_var(newer[key])):
				out.append(key)
		return out

	_logger.take_all()
	_logger.capture_all = true
	var loaded := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	_logger.capture_all = false
	var logged := _logger.take_all()
	var load_ok: bool = loaded != null and logged.is_empty() and loaded.unknown_keys() == names \
		and values_differ.call(loaded).is_empty() and ("newer_int" in loaded) \
		and not ("max_messages_in_chat" in loaded) and loaded.thanks_min_bits == 55 and loaded.kevin_channel_extras \
		and loaded.migrated_keys == PackedStringArray(["stream_blackout_bits_enabled"]) \
		and loaded.turn_stream_off_power_up_enabled and not loaded.is_cut_off()
	var save_ok := false
	var again_ok := false
	var stable := false
	var detail := "<not saved>"
	if loaded != null and ResourceSaver.save(loaded, resaved_path) == OK:
		var saved_text := FileAccess.get_file_as_string(resaved_path)
		var props := _tres_property_lines(saved_text)
		var end_last: bool = not props.is_empty() and props[props.size() - 1] == "%s = true" % RSSettings.FILE_END_KEY
		var in_order := true
		var last_pos := -1
		for key: String in newer:
			var pos := saved_text.find("\n%s = " % key)
			in_order = in_order and pos > last_pos
			last_pos = pos
		var dropped: bool = not saved_text.contains("max_messages_in_chat") and not saved_text.contains("stream_blackout_bits_enabled") \
			and saved_text.contains("\nturn_stream_off_power_up_enabled = true\n")
		var again := ResourceLoader.load(resaved_path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
		var again_differ: PackedStringArray = values_differ.call(again)
		save_ok = end_last and in_order and dropped
		again_ok = again != null and again_differ.is_empty() and again.unknown_keys() == names \
			and not again.is_cut_off() and again.migrated_keys.is_empty() and again.thanks_min_bits == 55
		if again != null and ResourceSaver.save(again, resaved2_path) == OK:
			var p1 := props.duplicate()
			var p2 := _tres_property_lines(FileAccess.get_file_as_string(resaved2_path))
			# The script line names an ext_resource id the saver may pick anew.
			p1.remove_at(0)
			if not p2.is_empty():
				p2.remove_at(0)
			stable = p1 == p2
		detail = "end_marker_last=%s newer_keys_in_order=%s retired_and_renamed_dropped=%s reloaded_differs=[%s]" % [
			end_last, in_order, dropped, ", ".join(again_differ)]
		again = null
	var load_detail := "loaded=%s logged_on_load=%d%s unknown_keys=[%s] differs=[%s]" % [loaded != null, logged.size(),
		"" if logged.is_empty() else " (first: %s)" % logged[0], ", ".join(loaded.unknown_keys()) if loaded != null else "",
		", ".join(values_differ.call(loaded))]
	loaded = null
	for p: String in [path, resaved_path, resaved2_path]:
		_remove_test_file(p)
	var cleaned: bool = not FileAccess.file_exists(path) and not FileAccess.file_exists(resaved_path) \
		and not FileAccess.file_exists(resaved2_path)
	_report(NAME, load_ok and save_ok and again_ok and stable and cleaned,
		"load_ok=%s (%s) save_ok=%s (%s) reload_ok=%s resave_same_lines=%s cleaned=%s" % [
		load_ok, load_detail, save_ok, detail, again_ok, stable, cleaned])


## Property lines of a .tres's [resource] section (blank lines and "; comments"
## skipped, CR stripped).
func _tres_property_lines(text: String) -> PackedStringArray:
	var out := PackedStringArray()
	var in_resource := false
	for raw: String in text.split("\n"):
		var line := raw.strip_edges()
		if line.begins_with("["):
			in_resource = line == "[resource]"
			continue
		if in_resource and not line.is_empty() and not line.begins_with(";"):
			out.append(line)
	return out


## Keys of `values` (except `skip`) whose value in `s` is not the one written.
func _retired_settings_differs(s: RSSettings, values: Dictionary, skip: String) -> PackedStringArray:
	var out := PackedStringArray()
	if s == null:
		out.append("<not an RSSettings>")
		return out
	for key: String in values:
		if key == skip:
			continue
		if var_to_str(s.get(key)) != var_to_str(str_to_var(values[key])):
			out.append(key)
	return out


## US spelling "center" (the British spelling was replaced everywhere). The
## config window's position option reads "Bottom center" / "Lower right" and no
## text the window shows (titles, labels, buttons, placeholders, tooltips,
## option items) has the British spelling; neither has any project source, scene,
## test or doc file outside addons/ and lib/ (third-party code).
## Settings: the label text was never stored. RSSettings.thanks_position holds
## the preset key ("bottom_center" / "lower_right", RSThanks.PRESETS), spelled
## "center" in every release, so nothing needs migrating. Old-format
## settings.tres probes (no thanks_position key, as written before the thanks
## banner existed; each preset key; a hand-typed British-spelled key that no
## release wrote) load to the same preset, the same option index and label
## (the expression win_config uses to select it) and the same screen region,
## and keep the other value they hold. Temp file in the smoke data dir, removed
## afterwards; RS.settings and settings.tres are not touched.
func _test_thanks_position_spelling() -> void:
	_begin()
	const NAME := "thanks_position_spelling"
	# Built at run time so the source scan below doesn't find this file.
	var british := "cent" + "re"
	var wc: RSWinConfig = RS.win_config
	var opt: OptionButton = wc.opt_thanks_position
	var labels_ok: bool = opt != null and opt.item_count == RSThanks.PRESETS.size() \
		and opt.get_item_text(0) == "Bottom center" and opt.get_item_text(1) == "Lower right"

	# Every text the config window shows, internal children included.
	var ui_hits := PackedStringArray()
	var stack: Array[Node] = [wc]
	while not stack.is_empty():
		var n: Node = stack.pop_back()
		stack.append_array(n.get_children(true))
		var texts := PackedStringArray()
		for prop: StringName in [&"text", &"placeholder_text", &"tooltip_text", &"title"]:
			var v: Variant = n.get(prop)
			if v is String:
				texts.append(v)
		if n is OptionButton:
			for i in (n as OptionButton).item_count:
				texts.append((n as OptionButton).get_item_text(i))
		for t: String in texts:
			if t.to_lower().contains(british):
				ui_hits.append("%s: '%s'" % [wc.get_path_to(n), t])

	# Project files (not addons/ or lib/, third-party code).
	var src_hits := PackedStringArray()
	var scanned := 0
	var exts: Array[String] = ["gd", "tscn", "tres", "md", "godot", "sh", "ps1", "cfg"]
	var todo: Array[String] = ["res://classes", "res://instances", "res://tests", "res://test", "res://docs",
		"res://shaders", "res://godot-patches"]
	var files: Array[String] = ["res://RSMain.gd", "res://README.md", "res://ROADMAP.md", "res://CLAUDE.md",
		"res://LINUX.md", "res://project.godot"]
	while not todo.is_empty():
		var dir_path: String = todo.pop_back()
		var d := DirAccess.open(dir_path)
		if d == null:
			continue
		for sub in d.get_directories():
			if not sub.begins_with("."):
				todo.append(dir_path.path_join(sub))
		for f in d.get_files():
			if f.get_extension() in exts:
				files.append(dir_path.path_join(f))
	for f in files:
		if not FileAccess.file_exists(f):
			continue
		scanned += 1
		var lines := FileAccess.get_file_as_string(f).split("\n")
		for i in lines.size():
			if lines[i].to_lower().contains(british):
				src_hits.append("%s:%d" % [f, i + 1])

	# Old-format settings files: [thanks_position value text ("" = key absent), expected preset].
	var probes: Array = [
		["", RSThanks.PRESET_BOTTOM_CENTER],
		['"bottom_center"', RSThanks.PRESET_BOTTOM_CENTER],
		['"lower_right"', RSThanks.PRESET_LOWER_RIGHT],
		['"bottom_%s"' % british, RSThanks.PRESET_BOTTOM_CENTER],
	]
	var path := ProjectSettings.globalize_path("user://smoke_thanks_position_spelling.tres")
	if not _in_smoke_dir(path):
		_report(NAME, false, "temp path not in the smoke data dir: %s" % path)
		return
	var vp := get_viewport().get_visible_rect().size
	var probe_bad := PackedStringArray()
	for p: Array in probes:
		var text := '[gd_resource type="Resource" script_class="RSSettings" format=3]\n\n' \
			+ '[ext_resource type="Script" uid="uid://dnej81t16ud80" path="res://classes/RSSettings.gd" id="1_rsset"]\n\n' \
			+ '[resource]\nscript = ExtResource("1_rsset")\napp_scale = 1.25\n'
		if p[0] != "":
			text += "thanks_position = %s\n" % p[0]
		_write_test_file(path, text)
		var s := ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
		var preset: String = RSThanks.preset_or_default(s.thanks_position) if s != null else "<not loaded>"
		var index: int = maxi(RSThanks.PRESETS.find(preset), 0)
		var want_index: int = RSThanks.PRESETS.find(p[1])
		var label: String = opt.get_item_text(index) if opt != null else "<no option>"
		var ok: bool = s != null and is_equal_approx(s.app_scale, 1.25) and preset == p[1] and index == want_index \
			and opt != null and label == opt.get_item_text(want_index) \
			and RSThanks.region(preset, vp) == RSThanks.region(p[1], vp)
		if not ok:
			probe_bad.append("%s -> %s (index %d '%s', expected %s)" % [p[0] if p[0] != "" else "<absent>", preset, index, label, p[1]])
		s = null
	_remove_test_file(path)
	var cleaned: bool = not FileAccess.file_exists(path)

	_report(NAME, labels_ok and ui_hits.is_empty() and scanned > 50 and src_hits.is_empty() and probe_bad.is_empty() and cleaned,
		"labels_ok=%s ui_hits=[%s] files_scanned=%d src_hits=[%s] probes_bad=[%s] cleaned=%s" % [
		labels_ok, "; ".join(ui_hits), scanned, ", ".join(src_hits), "; ".join(probe_bad), cleaned])


## An empty or invalid OBS port field keeps the previous port and doesn't mark
## the settings dirty; a valid one is assigned.
func _test_settings_obs_port_invalid() -> void:
	_begin()
	var pnl: Node = load("res://instances/settings/pnl_rs_setting.gd").new()
	var before: int = RS.settings.obs_websocket_port
	var ignored := true
	for text in ["", "abc", "0", "65536"]:
		pnl._on_ln_obs_port_text_changed(text)
		ignored = ignored and RS.settings.obs_websocket_port == before and not RS._settings_dirty
	var valid_port: int = 4455 if before != 4455 else 4456
	pnl._on_ln_obs_port_text_changed(str(valid_port))
	var accepted: bool = RS.settings.obs_websocket_port == valid_port and RS._settings_dirty
	# Restore the port and the file.
	RS.settings.obs_websocket_port = before
	RS.save_settings()
	pnl.free()
	_report("settings_obs_port_invalid", ignored and accepted and not RS._settings_dirty,
		"ignored=%s accepted=%s before=%d" % [ignored, accepted, before])


## Turn Stream Off controls in the config window, on the shown window before
## Start: the Power-up toggle exists and is off (RSSettings default false), the
## retired "Shut down stream" reward toggle is gone, the toggle is on the
## Interactions tab and the OBS WebSocket drawer on the Advanced tab, the drawer
## is collapsed by default, its password field is secret, and
## opening then closing the drawer (as a click does: btn_obs_drawer toggled)
## never changes the window size or natural_height and records no shown resize
## (config_shown_once covers the whole run too). Open, the rows still fit the
## width (no horizontal overflow); closed again, the drawer is hidden.
func _test_config_obs_drawer() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	await _physics_frames(2)
	var shown: bool = wc.visible
	var built: bool = wc.ck_turn_stream_off_power_up != null and not ("ck_shut_down_stream_reward" in wc) \
		and wc.find_child("ck_shut_down_stream_reward", true, false) == null \
		and wc.btn_obs_drawer != null and wc.gc_obs != null and wc.ln_obs_host != null \
		and wc.ln_obs_port != null and wc.ln_obs_password != null \
		and wc.ck_turn_stream_off_power_up.is_inside_tree() and wc.btn_obs_drawer.is_inside_tree() \
		and wc.ln_obs_password.is_inside_tree()
	if not built:
		_report("config_obs_drawer", false, "Turn Stream Off controls missing from the config window (or the retired reward toggle is back)")
		return
	var defaults_off: bool = s.turn_stream_off_power_up_enabled == false \
		and not wc.ck_turn_stream_off_power_up.button_pressed \
		and RSSettings.new().turn_stream_off_power_up_enabled == false
	var collapsed: bool = not wc.is_obs_drawer_open() and not wc.gc_obs.visible \
		and not wc.btn_obs_drawer.button_pressed and wc.btn_obs_drawer.toggle_mode
	var secret: bool = wc.ln_obs_password.secret == true
	var tabs_ok: bool = wc.tab_index_of(wc.ck_turn_stream_off_power_up) == RSWinConfig.TAB_INTERACTIONS \
		and wc.tab_index_of(wc.btn_obs_drawer) == RSWinConfig.TAB_ADVANCED \
		and wc.tab_index_of(wc.gc_obs) == RSWinConfig.TAB_ADVANCED
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()

	# Advanced tab (a click on it), then click: open.
	wc.select_tab(RSWinConfig.TAB_ADVANCED)
	await _physics_frames(2)
	wc.btn_obs_drawer.button_pressed = true
	await _physics_frames(3)
	await get_tree().process_frame
	var opened: bool = wc.is_obs_drawer_open() and wc.gc_obs.is_visible_in_tree() \
		and wc.ln_obs_password.is_visible_in_tree()
	var size_open: Vector2i = wc.size
	var secret_open: bool = wc.ln_obs_password.secret == true
	var fits_w: bool = wc.content_min_width() <= wc.scroll_viewport_width()
	# Click again: closed.
	wc.btn_obs_drawer.button_pressed = false
	await _physics_frames(3)
	await get_tree().process_frame
	var closed: bool = not wc.is_obs_drawer_open() and not wc.gc_obs.visible
	wc.select_tab(RSWinConfig.TAB_START)
	await _physics_frames(2)
	var same_size: bool = size_open == size0 and wc.size == size0 and wc.natural_height == natural0 \
		and _config_resized_shown.size() == resizes0
	_report("config_obs_drawer", shown and defaults_off and tabs_ok and collapsed and secret and opened and secret_open \
			and fits_w and closed and same_size,
		"shown=%s toggles_default_off=%s tabs(interactions/advanced)=%s collapsed_by_default=%s password_secret=%s opened=%s fits_width=%s closed=%s same_size=%s(%s open %s closed %s natural %d -> %d shown_resizes +%d)" % [
		shown, defaults_off, tabs_ok, collapsed, secret and secret_open, opened, fits_w, closed, same_size,
		size0, size_open, wc.size, natural0, wc.natural_height, _config_resized_shown.size() - resizes0])


## OBS scene & source names drawer (Advanced tab, under the OBS WebSocket
## drawer), on the shown window before Start: one field per
## RSSettings.OBS_NAME_DEFAULTS key, each showing the saved name (on the clean
## smoke data dir: the default, the name that used to be hard-coded, and
## RSSettings.new() holds the same defaults); the drawer is collapsed by
## default; opening and closing it never changes the window size or
## natural_height and records no shown resize; open, the rows fit the width.
## Enter in a field saves the trimmed name; a blank field stores the default
## and shows it again; X while running (discard_unsaved) drops an unsaved
## edit. The settings are put back as they were.
func _test_config_obs_names_drawer() -> void:
	_begin()
	const NAME := "config_obs_names_drawer"
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	await _physics_frames(2)
	var built: bool = wc.btn_obs_names_drawer != null and wc.gc_obs_names != null \
		and wc.btn_obs_names_drawer.is_inside_tree() and wc.obs_name_edits.size() == RSSettings.OBS_NAME_DEFAULTS.size()
	if not built:
		_report(NAME, false, "OBS names drawer missing from the config window (fields %d of %d)" % [
			wc.obs_name_edits.size(), RSSettings.OBS_NAME_DEFAULTS.size()])
		return
	var fresh := RSSettings.new()
	var defaults_ok := true
	var bad: PackedStringArray = []
	for key: StringName in RSSettings.OBS_NAME_DEFAULTS:
		var want: String = RSSettings.OBS_NAME_DEFAULTS[key]
		var ln: LineEdit = wc.obs_name_edits.get(key)
		if ln == null or str(fresh.get(key)) != want or s.obs_name(key) != want or ln.text != want \
				or wc.tab_index_of(ln) != RSWinConfig.TAB_ADVANCED:
			defaults_ok = false
			bad.append(String(key))
	var collapsed: bool = not wc.is_obs_names_drawer_open() and not wc.gc_obs_names.visible \
		and not wc.btn_obs_names_drawer.button_pressed
	var tab_ok: bool = wc.tab_index_of(wc.btn_obs_names_drawer) == RSWinConfig.TAB_ADVANCED \
		and wc.btn_obs_names_drawer.get_index() == wc.gc_obs.get_index() + 1
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()

	wc.select_tab(RSWinConfig.TAB_ADVANCED)
	await _physics_frames(2)
	wc.btn_obs_names_drawer.button_pressed = true
	await _physics_frames(3)
	await get_tree().process_frame
	var opened: bool = wc.is_obs_names_drawer_open() and (wc.obs_name_edits[&"obs_panda_no_media"] as LineEdit).is_visible_in_tree()
	var size_open: Vector2i = wc.size
	var fits_w: bool = wc.content_min_width() <= wc.scroll_viewport_width()

	# Enter saves the trimmed name; a blank field goes back to the default.
	var scene_was: String = s.obs_overlay_scene
	var music_was: String = s.obs_music_input
	var ln_scene: LineEdit = wc.obs_name_edits[&"obs_overlay_scene"]
	var ln_music: LineEdit = wc.obs_name_edits[&"obs_music_input"]
	ln_scene.text = "  Smoke Scene  "
	ln_music.text = "   "
	wc.apply_obs_name_fields()
	var saved: bool = s.obs_overlay_scene == "Smoke Scene" and ln_scene.text == "Smoke Scene" \
		and s.obs_music_input == "Mozilla" and ln_music.text == "Mozilla" and s.obs_name(&"obs_overlay_scene") == "Smoke Scene"
	var on_disk: RSSettings = ResourceLoader.load(RSSettings.get_settings_filepath(), "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var written: bool = on_disk != null and on_disk.obs_overlay_scene == "Smoke Scene"
	# An unsaved edit is dropped by X while running.
	ln_scene.text = "Unsaved Scene"
	wc.discard_unsaved()
	var discarded: bool = ln_scene.text == "Smoke Scene" and s.obs_overlay_scene == "Smoke Scene"
	# Put the names back (the defaults on the smoke data dir) and save.
	s.obs_overlay_scene = scene_was
	s.obs_music_input = music_was
	wc.load_obs_name_fields()
	RS.save_settings()

	wc.btn_obs_names_drawer.button_pressed = false
	await _physics_frames(3)
	await get_tree().process_frame
	var closed: bool = not wc.is_obs_names_drawer_open() and not wc.gc_obs_names.visible
	wc.select_tab(RSWinConfig.TAB_START)
	await _physics_frames(2)
	var same_size: bool = size_open == size0 and wc.size == size0 and wc.natural_height == natural0 \
		and _config_resized_shown.size() == resizes0
	_report(NAME, defaults_ok and collapsed and tab_ok and opened and fits_w and saved and written and discarded and closed and same_size,
		"defaults_shown=%s(%s) collapsed_by_default=%s tab_ok=%s opened=%s fits_width=%s enter_saves=%s on_disk=%s x_discards=%s closed=%s same_size=%s(%s open %s closed %s natural %d -> %d shown_resizes +%d)" % [
		defaults_ok, ", ".join(bad), collapsed, tab_ok, opened, fits_w, saved, written, discarded, closed, same_size,
		size0, size_open, wc.size, natural0, wc.natural_height, _config_resized_shown.size() - resizes0])


## Kevin's OBS actions use the configured OBS names (RSSettings
## OBS_NAME_DEFAULTS), still only with kevin_channel_extras on: with custom
## names set, the cig overlay / suggest-no-ads / colour / !toggle_music /
## !pandano / Do it! actions reach RSCustom.obs_hook with them (none of the
## defaults); with the extras off the same calls stay refused and silent; the
## floating-menu pixelate button reads its names from the settings too (only
## checked through NoOBSWS.obs_name: OBS is not connected here). A blank name
## means its default. The settings are put back as they were.
func _test_obs_names_configurable() -> void:
	await _settle()
	_begin()
	const NAME := "obs_names_configurable"
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var extras_was: bool = s.kevin_channel_extras
	var was: Dictionary = {}
	for key: StringName in RSSettings.OBS_NAME_DEFAULTS:
		was[key] = s.get(key)
	s.obs_overlay_scene = "SmokeScene"
	s.obs_brb_source = "SmokeBrb"
	s.obs_music_input = "SmokeMusic"
	s.obs_panda_no_media = "SmokePanda"
	s.obs_cam_cutout_source = "SmokeCut"
	s.obs_cam_composite_source = "SmokeComp"
	s.obs_colour_filter = "SmokeColour"
	s.obs_do_it_media = " SmokeDoIt.mp4 , "
	s.obs_pixelate_source = "SmokePix"
	s.obs_pixelate_filter = ""
	var obs: Array = []
	var sent: Array[String] = []
	c.chat_hook = func(m: String) -> void: sent.append(m)
	c.obs_hook = func(action: String, args: Array) -> void: obs.append([action, args])

	s.kevin_channel_extras = false
	var refused0: int = c.kevin_extras_refused
	c.toggle_cig_overlay()
	c.toggle_music()
	c.pandano()
	c.play_doit()
	c.change_streamer_colour("#ff0000")
	var off_silent: bool = obs.is_empty() and c.kevin_extras_refused - refused0 == 5

	s.kevin_channel_extras = true
	c.toggle_cig_overlay()
	c.suggest_no_ads()
	c.toggle_music()
	c.pandano()
	c.play_doit()
	c.change_streamer_colour("#ff0000")
	await _until(func(): return obs.size() >= 6, 1.0)
	var actions: PackedStringArray = []
	for o: Array in obs:
		actions.append("%s%s" % [o[0], o[1]])
	var joined := " ".join(actions)
	var on_custom: bool = obs.size() == 6 \
		and joined.contains("toggle_item_enabled[\"SmokeScene\", \"SmokeBrb\"]") \
		and joined.contains("suggest_no_ads[\"SmokeScene\", \"SmokeBrb\"]") \
		and joined.contains("toggle_input_mute[\"SmokeMusic\"]") \
		and joined.contains("restart_media[\"SmokePanda\"]") \
		and joined.contains("restart_media[\"SmokeDoIt.mp4\"]") \
		and joined.contains("set_item_filter_setting[\"SmokeCut\", \"SmokeComp\"") and joined.contains("\"SmokeColour\"") \
		and not joined.contains("Overlay Stream") and not joined.contains("BRB_text") and not joined.contains("Mozilla") \
		and not joined.contains("Panda_no") and not joined.contains("do_it_") and not joined.contains("Cam-")
	var menu_names: bool = NoOBSWS.obs_name(&"obs_pixelate_source") == "SmokePix" \
		and NoOBSWS.obs_name(&"obs_pixelate_filter") == "Blur" \
		and s.obs_name_list(&"obs_do_it_media") == PackedStringArray(["SmokeDoIt.mp4"]) \
		and RSSettings.new().obs_name_list(&"obs_do_it_media") == PackedStringArray(["do_it_1.mp4", "do_it_2.mp4", "do_it_3.mp4"])

	for key: StringName in was:
		s.set(key, was[key])
	s.kevin_channel_extras = extras_was
	c.chat_hook = Callable()
	c.obs_hook = Callable()
	_report(NAME, off_silent and on_custom and menu_names,
		"extras_off_silent=%s on_uses_custom_names=%s(obs=[%s]) blank_means_default+list=%s" % [
		off_silent, on_custom, joined, menu_names])


## Dummy Twitch app credentials for config_twitch_credentials_drawer (never
## real ones). The check fails if any of them shows up in the log.
const SMOKE_TWITCH_CLIENT_ID := "smoke-twitch-client-id-not-real"
const SMOKE_TWITCH_CLIENT_ID_2 := "smoke-twitch-client-id-2-not-real"
const SMOKE_TWITCH_CLIENT_SECRET := "smoke-twitch-client-secret-not-real"
const SMOKE_TWITCH_UNSAVED := "smoke-twitch-unsaved-not-real"


## Twitch app credentials drawer in the config window (M3), on the shown window
## before Start:
## - placed right above "Connect with Twitcher" (hs_twitch is still the row
##   under that button), collapsed by default, the secret field secret and
##   blank;
## - opening then closing it (as a click does) never changes the window size or
##   natural_height and records no shown resize (config_shown_once covers the
##   whole run too); open, the rows fit the width;
## - Enter saves: settings.tres re-read from disk holds the entered (trimmed)
##   dummy credentials and every other stored setting unchanged; blank fields
##   keep the saved values; a new ID alone replaces only the ID; an unsaved
##   edit is dropped by discard_unsaved (X while running); "Forget saved" clears
##   both on the next save, again with every other setting unchanged (this also
##   leaves client_id/client_secret empty, as _stub_network set them, so
##   RSTwitcher.start still aborts at Start);
## - nothing logged or printed meanwhile contains any of the dummy values.
## Details print booleans and key names only, never values.
func _test_config_twitch_credentials_drawer() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	await _physics_frames(2)
	var shown: bool = wc.visible
	var btn: Button = wc.btn_twitch_credentials_drawer
	var built: bool = btn != null and wc.gc_twitch_credentials != null and wc.ln_twitch_client_id != null \
		and wc.ln_twitch_client_secret != null and wc.btn_twitch_credentials_forget != null \
		and btn.is_inside_tree() and wc.ln_twitch_client_secret.is_inside_tree()
	if not built:
		_report("config_twitch_credentials_drawer", false, "Twitch credentials drawer missing from the config window")
		return
	var vb := wc.btn_connect_twitch.get_parent() as Container
	var connect_i: int = wc.btn_connect_twitch.get_index()
	var below: Node = vb.get_child(connect_i + 1) if connect_i + 1 < vb.get_child_count() else null
	var placed: bool = btn.get_parent() == vb and wc.gc_twitch_credentials.get_parent() == vb \
		and wc.gc_twitch_credentials.get_index() == btn.get_index() + 1 \
		and connect_i == wc.gc_twitch_credentials.get_index() + 1 \
		and below != null and below.name == &"hs_twitch"
	var collapsed: bool = not wc.is_twitch_credentials_drawer_open() and not wc.gc_twitch_credentials.visible \
		and not btn.button_pressed and btn.toggle_mode and btn.text == RSWinConfig.TWITCH_CREDENTIALS_DRAWER_CLOSED_TEXT
	var secret: bool = wc.ln_twitch_client_secret.secret == true and wc.ln_twitch_client_id.secret == false
	var secret_blank: bool = wc.ln_twitch_client_secret.text.is_empty()
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()

	# Click: open.
	btn.button_pressed = true
	await _physics_frames(3)
	await get_tree().process_frame
	var opened: bool = wc.is_twitch_credentials_drawer_open() and wc.ln_twitch_client_secret.is_visible_in_tree() \
		and wc.btn_twitch_credentials_forget.is_visible_in_tree() and btn.text == RSWinConfig.TWITCH_CREDENTIALS_DRAWER_OPEN_TEXT
	var size_open: Vector2i = wc.size
	var fits_w: bool = wc.content_min_width() <= wc.scroll_viewport_width()

	# --- save and reload (Enter in a field), logs captured ---
	var path := RSSettings.get_settings_filepath()
	RS.save_settings()
	var base := _settings_storage_snapshot(_reload_settings(path))
	_logger.take_all()
	_logger.take_prints()
	_logger.capture_all = true
	_logger.capture_prints = true
	wc.ln_twitch_client_id.text = "  %s " % SMOKE_TWITCH_CLIENT_ID
	wc.ln_twitch_client_secret.text = SMOKE_TWITCH_CLIENT_SECRET
	wc.apply_twitch_credentials()
	var disk1 := _reload_settings(path)
	var saved: bool = disk1 != null and disk1.client_id == SMOKE_TWITCH_CLIENT_ID \
		and disk1.client_secret == SMOKE_TWITCH_CLIENT_SECRET \
		and s.client_id == SMOKE_TWITCH_CLIENT_ID and s.client_secret == SMOKE_TWITCH_CLIENT_SECRET
	var others1 := _settings_snapshot_differs(base, _settings_storage_snapshot(disk1))
	var ui1: bool = wc.ln_twitch_client_id.text == SMOKE_TWITCH_CLIENT_ID and wc.ln_twitch_client_secret.text.is_empty() \
		and wc.has_saved_twitch_secret() \
		and wc.ln_twitch_client_secret.placeholder_text == RSWinConfig.TWITCH_SECRET_SAVED_PLACEHOLDER
	# Blank fields keep the saved values.
	wc.ln_twitch_client_id.text = ""
	wc.ln_twitch_client_secret.text = "   "
	wc.apply_twitch_credentials()
	var disk2 := _reload_settings(path)
	var blank_keeps: bool = disk2 != null and disk2.client_id == SMOKE_TWITCH_CLIENT_ID \
		and disk2.client_secret == SMOKE_TWITCH_CLIENT_SECRET and wc.ln_twitch_client_id.text == SMOKE_TWITCH_CLIENT_ID
	# A new ID alone replaces only the ID.
	wc.ln_twitch_client_id.text = SMOKE_TWITCH_CLIENT_ID_2
	wc.apply_twitch_credentials()
	var disk3 := _reload_settings(path)
	var id_replaced: bool = disk3 != null and disk3.client_id == SMOKE_TWITCH_CLIENT_ID_2 \
		and disk3.client_secret == SMOKE_TWITCH_CLIENT_SECRET
	# Unsaved edit, then X while running (discard_unsaved): dropped.
	wc.ln_twitch_client_id.text = SMOKE_TWITCH_UNSAVED
	wc.ln_twitch_client_secret.text = SMOKE_TWITCH_UNSAVED
	wc.discard_unsaved()
	var disk3b := _reload_settings(path)
	var discarded: bool = wc.ln_twitch_client_id.text == SMOKE_TWITCH_CLIENT_ID_2 and wc.ln_twitch_client_secret.text.is_empty() \
		and s.client_id == SMOKE_TWITCH_CLIENT_ID_2 and s.client_secret == SMOKE_TWITCH_CLIENT_SECRET \
		and disk3b != null and disk3b.client_id == SMOKE_TWITCH_CLIENT_ID_2
	# "Forget saved": both cleared on the next save, nothing else touched.
	wc.forget_twitch_credentials()
	var pending: bool = wc.twitch_credentials_forget_pending and wc.ln_twitch_client_id.text.is_empty() \
		and wc.ln_twitch_client_secret.placeholder_text == RSWinConfig.TWITCH_FORGET_PENDING_PLACEHOLDER \
		and s.client_id == SMOKE_TWITCH_CLIENT_ID_2
	wc.apply_twitch_credentials()
	var disk4 := _reload_settings(path)
	var forgotten: bool = pending and disk4 != null and disk4.client_id.is_empty() and disk4.client_secret.is_empty() \
		and s.client_id.is_empty() and s.client_secret.is_empty() and not wc.twitch_credentials_forget_pending \
		and not wc.has_saved_twitch_secret() \
		and wc.ln_twitch_client_secret.placeholder_text == RSWinConfig.TWITCH_SECRET_PLACEHOLDER
	var others4 := _settings_snapshot_differs(base, _settings_storage_snapshot(disk4))
	_logger.capture_all = false
	_logger.capture_prints = false
	var logged := _logger.take_all()
	logged.append_array(_logger.take_prints())
	var leaks := 0
	for line: String in logged:
		for v: String in [SMOKE_TWITCH_CLIENT_ID, SMOKE_TWITCH_CLIENT_ID_2, SMOKE_TWITCH_CLIENT_SECRET, SMOKE_TWITCH_UNSAVED]:
			if line.contains(v):
				leaks += 1
	var not_logged: bool = leaks == 0

	# Click again: closed.
	btn.button_pressed = false
	await _physics_frames(3)
	await get_tree().process_frame
	var closed: bool = not wc.is_twitch_credentials_drawer_open() and not wc.gc_twitch_credentials.visible \
		and btn.text == RSWinConfig.TWITCH_CREDENTIALS_DRAWER_CLOSED_TEXT
	var same_size: bool = size_open == size0 and wc.size == size0 and wc.natural_height == natural0 \
		and _config_resized_shown.size() == resizes0
	var others_kept: bool = not base.is_empty() and others1.is_empty() and others4.is_empty()
	_report("config_twitch_credentials_drawer", shown and placed and collapsed and secret and secret_blank and opened \
			and fits_w and saved and others_kept and ui1 and blank_keeps and id_replaced and discarded and forgotten \
			and not_logged and closed and same_size,
		"shown=%s placed_above_connect=%s collapsed_by_default=%s secret=%s secret_field_blank=%s opened=%s fits_width=%s saved_and_reloaded=%s others_kept=%s(differs after save: [%s] after forget: [%s]) ui_after_save=%s blank_keeps=%s id_replaced=%s unsaved_discarded=%s forget_clears=%s not_logged=%s(%d hit(s) in %d line(s)) closed=%s same_size=%s(%s open %s closed %s natural %d -> %d shown_resizes +%d)" % [
		shown, placed, collapsed, secret, secret_blank, opened, fits_w, saved, others_kept,
		", ".join(others1), ", ".join(others4), ui1, blank_keeps, id_replaced, discarded, forgotten,
		not_logged, leaks, logged.size(), closed, same_size,
		size0, size_open, wc.size, natural0, wc.natural_height, _config_resized_shown.size() - resizes0])


## Dummy values for twitch_zero_setup / relay_only_start (never real ones). The
## checks fail if any of them shows up in the log.
const SMOKE_ZERO_CLIENT_ID_A := "smoke-zero-client-id-a-not-real"
const SMOKE_ZERO_CLIENT_ID_B := "smoke-zero-client-id-b-not-real"
const SMOKE_ZERO_SECRET := "smoke-zero-secret-not-real"
const SMOKE_ZERO_SECRET_2 := "smoke-zero-secret-2-not-real"
const SMOKE_ZERO_DEVICE_TOKEN := "smoke-zero-device-token-not-real"
## Every EventSub type nivek can confirm in its ready frame
## (enabled_subscription_types, nivek PR #315).
const SMOKE_ALL_SUB_TYPES: Array = ["channel.cheer", "channel.channel_points_custom_reward_redemption.add",
	"channel.custom_power_up_redemption.add", "channel.follow", "channel.subscribe",
	"channel.subscription.gift", "channel.subscription.message", "channel.raid"]
const SMOKE_ZERO_BROADCASTER_ID := "900000001"
const SMOKE_ZERO_BROADCASTER_LOGIN := "rso_smoke_signed_in"


## M3 Task 2, zero hand-editing of Twitch settings, on the shown config window
## before Start (nothing here signs in for real or opens a connection; the
## RSTwitcher seams authorize_hook / current_user_hook stand in for the OAuth
## sign-in and the Get Users lookup). Reports twitch_zero_setup with one flag
## per part:
## - redirect_default: a fresh RSSettings has a blank redirect_url whose
##   effective value is RSSettings.TWITCH_REDIRECT_URL_DEFAULT, which is the
##   redirect URL of rs_main.tscn's OAuthSetting (what the sign-in uses); a
##   saved non-blank value is kept as it is; is_twitcher_setup() is true with
##   the redirect URL blank; the drawer shows the URL read-only.
## - broadcaster: a stubbed sign-in with a blank broadcaster_id fills id and
##   login from the signed-in account and saves them (re-read from disk); a
##   saved id is never replaced (no lookup made); a saved name is kept when only
##   the id was blank; a failed lookup fails the sign-in with a reason and
##   leaves the id blank; a stubbed sign-in without current_user_hook makes no
##   lookup.
## - forget_in_memory: credentials typed into the drawer reach Twitcher's
##   OAuthSetting at once; "Forget saved" + save clears them there at once (no
##   restart, no sign-in), and the sign-in failure reason says so.
## - client_switch: a fake saved sign-in (a fake section under the real token's
##   identifier in the throwaway user://auth.conf, no real token) is cleared
##   when the saved client ID changes, before "Connect with Twitcher" signs in
##   (the stubbed sign-in sees no saved sign-in); a secret-only change and
##   re-entering the same ID keep it.
## - skip_reasons: RSTwitcher.start_skip_reason for a device-token-only
##   install (relay-only), an app with no broadcaster and no connect coming,
##   one with a connect coming, and a complete setup.
## - same_size: the drawer opened (as a click does) and closed through all of
##   this: the window size, natural_height and recorded shown resizes do not
##   change (config_shown_once covers the whole run too).
## - not_logged: no dummy value appears in anything logged or printed.
## Everything is restored: settings as before (saved), seams cleared, not
## signed in, the auth.conf as it was.
func _test_twitch_zero_setup() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var tw: RSTwitcher = RS.twitcher
	var s: RSSettings = RS.settings
	var path := RSSettings.get_settings_filepath()
	await _physics_frames(2)
	var bad: PackedStringArray = []
	var shown: bool = wc.visible
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()
	var saved := {"broadcaster_id": s.broadcaster_id, "broadcaster_name": s.broadcaster_name,
		"client_id": s.client_id, "client_secret": s.client_secret, "redirect_url": s.redirect_url}
	var chat_broadcaster: TwitchUser = tw.twitch_chat.broadcaster_user
	var chat_sender: TwitchUser = tw.twitch_chat.sender_user
	_logger.take_all()
	_logger.take_prints()
	_logger.capture_all = true
	_logger.capture_prints = true
	wc.set_twitch_credentials_drawer_open(true)
	await _physics_frames(2)

	# --- redirect_default ---
	var fresh := RSSettings.new()
	var scene_url: String = tw.auth.oauth_setting.redirect_url if tw.auth != null and tw.auth.oauth_setting != null else ""
	var kept := RSSettings.new()
	kept.redirect_url = "http://localhost:7777/custom"
	var full := RSSettings.new()
	full.client_id = SMOKE_ZERO_CLIENT_ID_A
	full.client_secret = SMOKE_ZERO_SECRET
	full.broadcaster_id = SMOKE_ZERO_BROADCASTER_ID
	var redirect_ok: bool = fresh.redirect_url.is_empty() \
		and fresh.effective_redirect_url() == RSSettings.TWITCH_REDIRECT_URL_DEFAULT \
		and scene_url == RSSettings.TWITCH_REDIRECT_URL_DEFAULT \
		and kept.effective_redirect_url() == "http://localhost:7777/custom" \
		and full.is_twitcher_setup() and full.redirect_url.is_empty() \
		and wc.ln_twitch_redirect_url != null and wc.ln_twitch_redirect_url.is_visible_in_tree() \
		and not wc.ln_twitch_redirect_url.editable \
		and wc.ln_twitch_redirect_url.text == RSSettings.TWITCH_REDIRECT_URL_DEFAULT
	if not redirect_ok:
		bad.append("redirect: fresh_blank=%s effective_default=%s scene_matches=%s kept=%s setup_with_blank=%s drawer_row=%s" % [
			fresh.redirect_url.is_empty(), fresh.effective_redirect_url() == RSSettings.TWITCH_REDIRECT_URL_DEFAULT,
			scene_url == RSSettings.TWITCH_REDIRECT_URL_DEFAULT,
			kept.effective_redirect_url() == "http://localhost:7777/custom", full.is_twitcher_setup(),
			wc.ln_twitch_redirect_url != null and wc.ln_twitch_redirect_url.text == RSSettings.TWITCH_REDIRECT_URL_DEFAULT])

	# --- broadcaster ---
	var lookups := [0]
	var who := [{"id": SMOKE_ZERO_BROADCASTER_ID, "login": SMOKE_ZERO_BROADCASTER_LOGIN}]
	tw.authorize_hook = func() -> bool: return true
	tw.current_user_hook = func() -> Dictionary:
		lookups[0] += 1
		return who[0]
	s.broadcaster_id = ""
	s.broadcaster_name = ""
	var resolved0: int = tw.broadcaster_ids_resolved
	var ok1: bool = await tw.authorize()
	var disk1 := _reload_settings(path)
	var filled: bool = ok1 and lookups[0] == 1 and s.broadcaster_id == SMOKE_ZERO_BROADCASTER_ID \
		and s.broadcaster_name == SMOKE_ZERO_BROADCASTER_LOGIN and tw.broadcaster_ids_resolved == resolved0 + 1 \
		and disk1 != null and disk1.broadcaster_id == SMOKE_ZERO_BROADCASTER_ID \
		and disk1.broadcaster_name == SMOKE_ZERO_BROADCASTER_LOGIN \
		and tw.twitch_chat.broadcaster_user != null and tw.twitch_chat.broadcaster_user.id == SMOKE_ZERO_BROADCASTER_ID
	# A saved id is never replaced: no lookup at all.
	who[0] = {"id": "900000002", "login": "rso_smoke_other"}
	var ok2: bool = await tw.authorize()
	var never_replaced: bool = ok2 and lookups[0] == 1 and s.broadcaster_id == SMOKE_ZERO_BROADCASTER_ID \
		and s.broadcaster_name == SMOKE_ZERO_BROADCASTER_LOGIN
	# Only the id blank: the saved name stays.
	s.broadcaster_id = ""
	s.broadcaster_name = "rso_smoke_kept_name"
	var ok3: bool = await tw.authorize()
	var name_kept: bool = ok3 and s.broadcaster_id == "900000002" and s.broadcaster_name == "rso_smoke_kept_name"
	# The lookup fails: the sign-in fails with a reason, the id stays blank.
	s.broadcaster_id = ""
	who[0] = {}
	var ok4: bool = await tw.authorize()
	var lookup_fail: bool = not ok4 and s.broadcaster_id.is_empty() and not tw.last_connect_error.is_empty()
	# Stubbed sign-in without current_user_hook: no lookup, the sign-in succeeds.
	tw.current_user_hook = Callable()
	var lookups_before: int = lookups[0]
	var ok5: bool = await tw.authorize()
	var no_lookup: bool = ok5 and lookups[0] == lookups_before and s.broadcaster_id.is_empty() \
		and tw.last_connect_error.is_empty()
	var broadcaster_ok: bool = filled and never_replaced and name_kept and lookup_fail and no_lookup
	if not broadcaster_ok:
		bad.append("broadcaster: filled=%s never_replaced=%s name_kept=%s lookup_fail=%s no_lookup=%s" % [
			filled, never_replaced, name_kept, lookup_fail, no_lookup])
	s.broadcaster_id = str(saved["broadcaster_id"])
	s.broadcaster_name = str(saved["broadcaster_name"])
	wc.clear_twitch_result()

	# --- forget_in_memory ---
	var setting: OAuthSetting = tw.auth.oauth_setting
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_A
	wc.ln_twitch_client_secret.text = SMOKE_ZERO_SECRET
	wc.apply_twitch_credentials()
	var applied_now: bool = setting.client_id == SMOKE_ZERO_CLIENT_ID_A and setting.get_client_secret() == SMOKE_ZERO_SECRET
	wc.forget_twitch_credentials()
	wc.apply_twitch_credentials()
	var cleared_now: bool = s.client_id.is_empty() and s.client_secret.is_empty() \
		and setting.client_id.is_empty() and setting.client_secret.is_empty() and setting.get_client_secret().is_empty() \
		and tw.sign_in_failure_reason() == "no Twitch client ID in settings"
	# apply_credentials itself (what every sign-in/connect runs) with blank settings.
	setting.client_id = SMOKE_ZERO_CLIENT_ID_B
	setting.set_client_secret(SMOKE_ZERO_SECRET_2)
	tw.apply_credentials()
	var apply_clears: bool = setting.client_id.is_empty() and setting.client_secret.is_empty()
	var forget_ok: bool = applied_now and cleared_now and apply_clears
	if not forget_ok:
		bad.append("forget_in_memory: applied_now=%s cleared_now=%s apply_clears=%s" % [applied_now, cleared_now, apply_clears])

	# --- client_switch ---
	var token: OAuthToken = tw.auth.token
	var cache: String = token._cache_path
	var ident: String = token._identifier
	var cache_abs: String = ProjectSettings.globalize_path(cache)
	var cache_existed: bool = FileAccess.file_exists(cache)
	var cache_before: PackedByteArray = FileAccess.get_file_as_bytes(cache) if cache_existed else PackedByteArray()
	var fake_sign_in := func() -> void:
		var cfg := ConfigFile.new()
		cfg.load(cache)
		cfg.set_value(ident, "access_token", "not-a-token")
		cfg.set_value(ident, "expire_date", 1)
		cfg.save(cache)
	var forgotten0: int = tw.sign_ins_forgotten
	fake_sign_in.call()
	var faked: bool = RSTwitcher.cache_has_sign_in(cache, ident)
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_A
	wc.ln_twitch_client_secret.text = SMOKE_ZERO_SECRET
	wc.apply_twitch_credentials()
	var first_cleared: bool = faked and not RSTwitcher.cache_has_sign_in(cache, ident) and tw.sign_ins_forgotten == forgotten0 + 1
	fake_sign_in.call()
	wc.ln_twitch_client_secret.text = SMOKE_ZERO_SECRET_2
	wc.apply_twitch_credentials()
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_A
	wc.apply_twitch_credentials()
	var kept_same: bool = RSTwitcher.cache_has_sign_in(cache, ident) and tw.sign_ins_forgotten == forgotten0 + 1 \
		and s.client_secret == SMOKE_ZERO_SECRET_2
	# Another ID typed, then "Connect with Twitcher": cleared before the sign-in.
	var seen_at_sign_in := [true]
	tw.authorize_hook = func() -> bool:
		seen_at_sign_in[0] = RSTwitcher.cache_has_sign_in(cache, ident) or tw.has_saved_sign_in()
		return false
	tw.is_authorized = true
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_B
	await wc._on_btn_connect_twitch_pressed()
	var switch_cleared: bool = not seen_at_sign_in[0] and tw.sign_ins_forgotten == forgotten0 + 2 \
		and s.client_id == SMOKE_ZERO_CLIENT_ID_B and setting.client_id == SMOKE_ZERO_CLIENT_ID_B \
		and not RSTwitcher.cache_has_sign_in(cache, ident)
	var switch_ok: bool = first_cleared and kept_same and switch_cleared
	if not switch_ok:
		bad.append("client_switch: first_cleared=%s secret_only_and_same_id_keep=%s cleared_before_sign_in=%s" % [
			first_cleared, kept_same, switch_cleared])
	wc.clear_twitch_result()
	if cache_existed:
		var f := FileAccess.open(cache, FileAccess.WRITE)
		if f != null:
			f.store_buffer(cache_before)
			f.close()
	elif FileAccess.file_exists(cache):
		DirAccess.remove_absolute(cache_abs)

	# --- skip_reasons ---
	var relay_only := RSSettings.new()
	relay_only.nivek_device_token = SMOKE_ZERO_DEVICE_TOKEN
	var no_bc := RSSettings.new()
	no_bc.client_id = SMOKE_ZERO_CLIENT_ID_A
	no_bc.client_secret = SMOKE_ZERO_SECRET
	var r_relay: String = RSTwitcher.start_skip_reason(relay_only, true)
	var r_wait: String = RSTwitcher.start_skip_reason(no_bc, false)
	var skip_ok: bool = r_relay.contains("relay-only") and not relay_only.is_twitcher_setup() \
		and not r_wait.is_empty() and not r_wait.contains("relay-only") \
		and RSTwitcher.start_skip_reason(no_bc, true).is_empty() \
		and RSTwitcher.start_skip_reason(full, false).is_empty()
	if not skip_ok:
		bad.append("skip_reasons: relay='%s' wait='%s'" % [r_relay, r_wait])

	# --- restore ---
	tw.authorize_hook = Callable()
	tw.current_user_hook = Callable()
	tw.is_authorized = false
	tw.last_connect_error = ""
	for k: String in saved:
		s.set(k, saved[k])
	tw.twitch_chat.broadcaster_user = chat_broadcaster
	tw.twitch_chat.sender_user = chat_sender
	tw.apply_broadcaster_id(str(saved["broadcaster_id"]))
	tw.apply_credentials()
	RS.save_settings()
	wc.load_twitch_credential_fields()
	wc.clear_twitch_result()
	wc.refresh_twitch_button()
	wc.set_twitch_credentials_drawer_open(false)
	await _physics_frames(3)
	await get_tree().process_frame
	_logger.capture_all = false
	_logger.capture_prints = false
	var logged := _logger.take_all()
	logged.append_array(_logger.take_prints())
	var leaks := 0
	for line: String in logged:
		for v: String in [SMOKE_ZERO_CLIENT_ID_A, SMOKE_ZERO_CLIENT_ID_B, SMOKE_ZERO_SECRET, SMOKE_ZERO_SECRET_2,
				SMOKE_ZERO_DEVICE_TOKEN, "not-a-token"]:
			if line.contains(v):
				leaks += 1
	var not_logged: bool = leaks == 0
	var restored: bool = s.client_id == str(saved["client_id"]) and s.broadcaster_id == str(saved["broadcaster_id"]) \
		and not wc.is_twitch_credentials_drawer_open() and not tw.started and not tw.is_connected_to_twitch
	var same_size: bool = wc.size == size0 and wc.natural_height == natural0 and _config_resized_shown.size() == resizes0
	_report("twitch_zero_setup", shown and redirect_ok and broadcaster_ok and forget_ok and switch_ok and skip_ok \
			and not_logged and restored and same_size,
		"shown=%s redirect_default=%s broadcaster=%s forget_in_memory=%s client_switch=%s skip_reasons=%s not_logged=%s(%d hit(s) in %d line(s)) restored=%s same_size=%s(%s -> %s natural %d -> %d shown_resizes +%d)%s" % [
		shown, redirect_ok, broadcaster_ok, forget_ok, switch_ok, skip_ok, not_logged, leaks, logged.size(), restored,
		same_size, size0, wc.size, natural0, wc.natural_height, _config_resized_shown.size() - resizes0,
		"" if bad.is_empty() else " | " + "; ".join(bad)])


## PR #74 low (fetch_signed_in_user could hang): a Get Users lookup that
## stalls (a 403 the add-on retries, a hang) must fail the sign-in after
## RSTwitcher.signed_in_user_timeout_s instead of leaving "Connect with
## Twitcher" busy (_twitch_connecting) until restart. Pre-Start, on the shown
## config window; the sign-in and the lookup are stubbed (authorize_hook /
## current_user_hook, no network) and the timeout is cut to 0.2 s so this
## stays fast. Reports twitch_user_lookup_timeout:
## - fails_cleanly: the button press returns before the lookup answers, the
##   button is enabled again, its result is "Connect failed: signed in, but
##   could not read your Twitch account", broadcaster_id stays blank, one
##   timeout counted.
## - late_ignored: the lookup's answer, arriving after the timeout, changes
##   nothing (no broadcaster_id, nothing resolved, no connect signal, same
##   error).
## - fast_ok: a lookup that answers in time still fills the (dummy) id and
##   counts no timeout.
## - same_size: no resize of the shown window. Everything is restored.
func _test_twitch_user_lookup_timeout() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var tw: RSTwitcher = RS.twitcher
	var s: RSSettings = RS.settings
	await _physics_frames(2)
	const TIMEOUT_S := 0.2
	const LATE_S := 0.8
	var shown: bool = wc.visible
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()
	var saved_bid: String = s.broadcaster_id
	var saved_bname: String = s.broadcaster_name
	var saved_timeout: float = tw.signed_in_user_timeout_s
	var chat_broadcaster: TwitchUser = tw.twitch_chat.broadcaster_user
	var chat_sender: TwitchUser = tw.twitch_chat.sender_user
	s.broadcaster_id = ""
	s.broadcaster_name = ""
	tw.signed_in_user_timeout_s = TIMEOUT_S
	var answered := [0]
	var connected := [0]
	var failed := [0]
	var on_connected := func() -> void: connected[0] += 1
	var on_failed := func(_reason: String) -> void: failed[0] += 1
	tw.authorize_hook = func() -> bool: return true
	tw.current_user_hook = func() -> Dictionary:
		await get_tree().create_timer(LATE_S).timeout
		answered[0] += 1
		return {"id": SMOKE_ZERO_BROADCASTER_ID, "login": SMOKE_ZERO_BROADCASTER_LOGIN}
	var timeouts0: int = tw.signed_in_user_timeouts
	var resolved0: int = tw.broadcaster_ids_resolved
	var t0 := Time.get_ticks_msec()
	await wc._on_btn_connect_twitch_pressed()
	var took_s: float = (Time.get_ticks_msec() - t0) / 1000.0
	var err0: String = tw.last_connect_error
	var fails_cleanly: bool = took_s < LATE_S and answered[0] == 0 and not wc._twitch_connecting \
		and not wc.btn_connect_twitch.disabled and err0 == "signed in, but could not read your Twitch account" \
		and wc.twitch_result_text == RSWinConfig.twitch_error_text(err0) and not wc.twitch_result_ok \
		and s.broadcaster_id.is_empty() and tw.signed_in_user_timeouts == timeouts0 + 1

	# The stalled lookup answers late: dropped.
	tw.connected_to_twitch.connect(on_connected)
	tw.connect_failed.connect(on_failed)
	var late_arrived: bool = await _until(func(): return answered[0] == 1, LATE_S + 2.0)
	await _physics_frames(3)
	var late_ignored: bool = late_arrived and s.broadcaster_id.is_empty() and s.broadcaster_name.is_empty() \
		and tw.broadcaster_ids_resolved == resolved0 \
		and connected[0] == 0 and failed[0] == 0 and tw.last_connect_error == err0 \
		and tw.signed_in_user_timeouts == timeouts0 + 1 and not wc._twitch_connecting
	tw.connected_to_twitch.disconnect(on_connected)
	tw.connect_failed.disconnect(on_failed)

	# A lookup that answers in time still works.
	tw.current_user_hook = func() -> Dictionary:
		return {"id": SMOKE_ZERO_BROADCASTER_ID, "login": SMOKE_ZERO_BROADCASTER_LOGIN}
	var ok_fast: bool = await tw.authorize()
	await _wait(TIMEOUT_S + 0.1) # its timer fires after the answer: ignored
	var fast_ok: bool = ok_fast and s.broadcaster_id == SMOKE_ZERO_BROADCASTER_ID \
		and tw.broadcaster_ids_resolved == resolved0 + 1 and tw.signed_in_user_timeouts == timeouts0 + 1 \
		and tw.last_connect_error.is_empty()

	# --- restore ---
	tw.authorize_hook = Callable()
	tw.current_user_hook = Callable()
	tw.signed_in_user_timeout_s = saved_timeout
	tw.is_authorized = false
	tw.last_connect_error = ""
	s.broadcaster_id = saved_bid
	s.broadcaster_name = saved_bname
	tw.twitch_chat.broadcaster_user = chat_broadcaster
	tw.twitch_chat.sender_user = chat_sender
	tw.apply_broadcaster_id(saved_bid)
	RS.save_settings()
	wc.clear_twitch_result()
	wc.refresh_twitch_button()
	await _physics_frames(2)
	var restored: bool = s.broadcaster_id == saved_bid and tw.signed_in_user_timeout_s == RSTwitcher.SIGNED_IN_USER_TIMEOUT_S \
		and not tw.started and not tw.is_connected_to_twitch
	var same_size: bool = wc.size == size0 and wc.natural_height == natural0 and _config_resized_shown.size() == resizes0
	_report("twitch_user_lookup_timeout", shown and fails_cleanly and late_ignored and fast_ok and restored and same_size,
		"shown=%s fails_cleanly=%s(took %.2f s, timeout %.1f s, error '%s') late_ignored=%s(arrived=%s) fast_ok=%s restored=%s same_size=%s(%s -> %s shown_resizes +%d)" % [
		shown, fails_cleanly, took_s, TIMEOUT_S, err0, late_ignored, late_arrived, fast_ok, restored,
		same_size, size0, wc.size, _config_resized_shown.size() - resizes0])


## Dummy live sign-in for twitch_client_id_mid_stream (never a real value).
## Only the refresh token and expiry are faked: assigning OAuthToken's access
## token emits `authorized`, which TwitchIRC answers by (re)connecting.
const SMOKE_LIVE_REFRESH := "smoke-live-refresh-not-real"


## PR #74 low (client ID changed while RS.overlay_active): a client ID change
## saved while the overlay runs must not wipe the live sign-in under the
## running EventSub/chat session; it is applied at the next "Reconnect with
## Twitcher" or restart (RSTwitcher.defer_sign_in_reset). After Start, on the
## config window reopened mid-stream, with application A "signed in" (dummy
## refresh token + expiry in memory, a fake section in the throwaway
## user://auth.conf).
## Reports twitch_client_id_mid_stream:
## - deferred: B typed + Enter is saved (on disk too) but the in-memory token,
##   the in-memory application (A, its secret) and the saved sign-in are kept;
##   a reset is pending (marker file written); the connect button's tooltip and
##   the drawer's tooltips say so.
## - secret_deferred: a secret change while pending applies nothing either.
## - cancelled: back to A cancels the pending reset (marker gone), live kept.
## - save_failed (#75 low): B typed + Enter while settings saves are refused:
##   the reset is pending in memory but no marker is written (disk still holds
##   A); the next good save writes it; back to A removes it again.
## - save_return: "Save & Return" with B defers the same way.
## - reconnect: "Reconnect with Twitcher" (stubbed sign-in, fails, no network)
##   clears the old sign-in and applies B before the sign-in runs; nothing
##   pending afterwards, the button is free again.
## - restart: a marker left by a previous run clears the saved sign-in at
##   launch (RSTwitcher._ready).
## - same_size: no resize of the shown window (shown_resizes +0).
## - not_logged: no dummy value logged. Everything is restored.
func _test_twitch_client_id_mid_stream() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var tw: RSTwitcher = RS.twitcher
	var s: RSSettings = RS.settings
	var path := RSSettings.get_settings_filepath()
	var setting: OAuthSetting = tw.auth.oauth_setting
	var token: OAuthToken = tw.auth.token
	var cache: String = token._cache_path
	var ident: String = token._identifier
	var marker: String = RSTwitcher.SIGN_IN_RESET_MARKER
	var cache_existed: bool = FileAccess.file_exists(cache)
	var cache_before: PackedByteArray = FileAccess.get_file_as_bytes(cache) if cache_existed else PackedByteArray()
	var saved := {"broadcaster_id": s.broadcaster_id, "broadcaster_name": s.broadcaster_name,
		"client_id": s.client_id, "client_secret": s.client_secret}
	var saved_tok := [token._refresh_token, token._expire_date]
	var chat_broadcaster: TwitchUser = tw.twitch_chat.broadcaster_user
	var chat_sender: TwitchUser = tw.twitch_chat.sender_user
	var fake_sign_in := func() -> void:
		var cfg := ConfigFile.new()
		cfg.load(cache)
		cfg.set_value(ident, "access_token", "not-a-token")
		cfg.set_value(ident, "expire_date", 1)
		cfg.save(cache)
	_logger.take_all()
	_logger.take_prints()
	_logger.capture_all = true
	_logger.capture_prints = true

	RS.btn_floating_menu._on_btn_settings_v2_pressed()
	await _physics_frames(2)
	var active: bool = RS.overlay_active and wc.visible and wc.btn_primary.text == RSWinConfig.PRIMARY_RETURN_TEXT
	var size0: Vector2i = wc.size
	var resizes0: int = _config_resized_shown.size()
	# The live session: application A, signed in.
	s.client_id = SMOKE_ZERO_CLIENT_ID_A
	s.client_secret = SMOKE_ZERO_SECRET
	s.broadcaster_id = ""
	tw.apply_credentials()
	token._refresh_token = SMOKE_LIVE_REFRESH
	token._expire_date = int(Time.get_unix_time_from_system()) + 3600
	fake_sign_in.call()
	wc.load_twitch_credential_fields()
	wc.set_twitch_credentials_drawer_open(true)
	await _physics_frames(2)
	var forgotten0: int = tw.sign_ins_forgotten
	var live_kept := func() -> bool:
		return token._refresh_token == SMOKE_LIVE_REFRESH \
			and token.is_token_valid() and setting.client_id == SMOKE_ZERO_CLIENT_ID_A \
			and setting.get_client_secret() == SMOKE_ZERO_SECRET and RSTwitcher.cache_has_sign_in(cache, ident) \
			and tw.sign_ins_forgotten == forgotten0

	# --- deferred ---
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_B
	wc.apply_twitch_credentials()
	var disk := _reload_settings(path)
	var deferred: bool = s.client_id == SMOKE_ZERO_CLIENT_ID_B and disk != null and disk.client_id == SMOKE_ZERO_CLIENT_ID_B \
		and live_kept.call() and tw.sign_in_reset_pending and FileAccess.file_exists(marker) \
		and wc.btn_connect_twitch.tooltip_text.contains("signs in again") \
		and wc.ln_twitch_client_id.tooltip_text.contains("Reconnect with Twitcher") \
		and wc.btn_twitch_credentials_drawer.tooltip_text.contains("restart")
	# --- secret_deferred ---
	wc.ln_twitch_client_secret.text = SMOKE_ZERO_SECRET_2
	wc.apply_twitch_credentials()
	var secret_deferred: bool = s.client_secret == SMOKE_ZERO_SECRET_2 and live_kept.call() and tw.sign_in_reset_pending
	# --- cancelled ---
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_A
	wc.apply_twitch_credentials()
	var cancelled: bool = s.client_id == SMOKE_ZERO_CLIENT_ID_A and not tw.sign_in_reset_pending \
		and not FileAccess.file_exists(marker) and live_kept.call()
	# --- save_failed (#75 low): a client ID change whose save fails leaves no
	# marker (settings.tres still holds A, so a restart must keep the sign-in);
	# the next good save writes it. The block is set on the loader directly
	# (not block_settings_save) so no warning band enters the shown window. ---
	var loader: RSLoader = RS.loader
	var block_was: String = loader.settings_save_block_reason
	# Errors raised so far in this check are kept (and fail it), not dropped below.
	var errs_before_block: PackedStringArray = _logger.take()
	loader.settings_save_block_reason = "smoke save_failed"
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_B
	wc.apply_twitch_credentials()
	var disk_failed := _reload_settings(path)
	var save_failed: bool = s.client_id == SMOKE_ZERO_CLIENT_ID_B and tw.sign_in_reset_pending \
		and not FileAccess.file_exists(marker) and disk_failed != null and disk_failed.client_id == SMOKE_ZERO_CLIENT_ID_A \
		and live_kept.call()
	loader.settings_save_block_reason = block_was
	# The refused save's push_error is expected here; drop it so _report doesn't count it.
	_logger.take()
	var good_save_ok: bool = RS.save_settings() == OK
	save_failed = save_failed and good_save_ok and FileAccess.file_exists(marker) and tw.sign_in_reset_pending
	# Back to A (cancel, marker removed by the good save) so save_return starts as before.
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_A
	wc.apply_twitch_credentials()
	save_failed = save_failed and not tw.sign_in_reset_pending and not FileAccess.file_exists(marker)
	# --- save_return ---
	wc.ln_twitch_client_id.text = SMOKE_ZERO_CLIENT_ID_B
	wc.btn_primary.pressed.emit()
	await _physics_frames(2)
	var save_return: bool = not wc.visible and RS.overlay_active and s.client_id == SMOKE_ZERO_CLIENT_ID_B \
		and live_kept.call() and tw.sign_in_reset_pending and FileAccess.file_exists(marker)
	RS.btn_floating_menu._on_btn_settings_v2_pressed()
	await _physics_frames(2)
	var size1: Vector2i = wc.size
	# --- reconnect ---
	var seen := [false]
	tw.authorize_hook = func() -> bool:
		seen[0] = not token.has_refresh_token() and not token.is_token_valid() and not RSTwitcher.cache_has_sign_in(cache, ident) \
			and setting.client_id == SMOKE_ZERO_CLIENT_ID_B and not tw.sign_in_reset_pending
		return false
	await wc._on_btn_connect_twitch_pressed()
	var reconnected: bool = wc.visible and seen[0] and tw.sign_ins_forgotten == forgotten0 + 1 \
		and not tw.sign_in_reset_pending and not FileAccess.file_exists(marker) and not wc._twitch_connecting \
		and not wc.btn_connect_twitch.disabled and not tw.is_connected_to_twitch
	# --- restart ---
	fake_sign_in.call()
	var mf := FileAccess.open(marker, FileAccess.WRITE)
	if mf != null:
		mf.store_line("smoke")
		mf.close()
	tw.sign_in_reset_pending = false
	tw._ready()
	var restart_ok: bool = not RSTwitcher.cache_has_sign_in(cache, ident) and not FileAccess.file_exists(marker) \
		and tw.sign_ins_forgotten == forgotten0 + 2 and not tw.sign_in_reset_pending

	# --- restore ---
	tw.authorize_hook = Callable()
	tw.is_authorized = false
	tw.last_connect_error = ""
	tw.sign_in_reset_pending = false
	if FileAccess.file_exists(marker):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(marker))
	token._refresh_token = str(saved_tok[0])
	token._expire_date = int(saved_tok[1])
	if cache_existed:
		var f := FileAccess.open(cache, FileAccess.WRITE)
		if f != null:
			f.store_buffer(cache_before)
			f.close()
	elif FileAccess.file_exists(cache):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(cache))
	for k: String in saved:
		s.set(k, saved[k])
	tw.twitch_chat.broadcaster_user = chat_broadcaster
	tw.twitch_chat.sender_user = chat_sender
	tw.apply_broadcaster_id(str(saved["broadcaster_id"]))
	tw.apply_credentials()
	RS.save_settings()
	wc.load_twitch_credential_fields()
	wc.clear_twitch_result()
	wc.refresh_twitch_button()
	wc.set_twitch_credentials_drawer_open(false)
	await _physics_frames(2)
	var resized: int = _config_resized_shown.size() - resizes0
	RS.enter_overlay_mode()
	await _physics_frames(2)
	_logger.capture_all = false
	_logger.capture_prints = false
	var logged := _logger.take_all()
	logged.append_array(_logger.take_prints())
	var leaks := 0
	for line: String in logged:
		for v: String in [SMOKE_ZERO_CLIENT_ID_A, SMOKE_ZERO_CLIENT_ID_B, SMOKE_ZERO_SECRET, SMOKE_ZERO_SECRET_2,
				SMOKE_LIVE_REFRESH, "not-a-token"]:
			if line.contains(v):
				leaks += 1
	var not_logged: bool = leaks == 0
	var restored: bool = s.client_id == str(saved["client_id"]) and not wc.visible and RS.overlay_active \
		and not tw.sign_in_reset_pending and not FileAccess.file_exists(marker)
	var same_size: bool = resized == 0
	var no_early_errs: bool = errs_before_block.is_empty()
	_report("twitch_client_id_mid_stream", active and deferred and secret_deferred and cancelled and save_failed and save_return \
			and reconnected and restart_ok and not_logged and restored and same_size and no_early_errs,
		"active=%s deferred=%s secret_deferred=%s cancelled=%s save_failed_no_marker=%s save_return=%s reconnect=%s restart=%s not_logged=%s(%d hit(s) in %d line(s)) restored=%s same_size=%s(%s, reopened %s, shown_resizes +%d)%s" % [
		active, deferred, secret_deferred, cancelled, save_failed, save_return, reconnected, restart_ok, not_logged, leaks,
		logged.size(), restored, same_size, size0, size1, resized,
		"" if no_early_errs else " | error before the save block: %s" % errs_before_block[0]])


## Relay-only launch (M3): after "Save & Start Overlay" (startup_after_start)
## with no Twitch application in the settings, Twitch was told to start but
## left itself off with no error (no EventSub/chat bound, not connected, no
## connect error, no reconnect loop: nothing is ready to reconnect). Then the
## settings of a fresh install with only a peanutbudder device token (dummy,
## relay url set, no socket opened: RSNivekRelay.start is not called again):
## the relay becomes the cheer source, RSTwitcher.start() again stays off for
## the same relay-only reason, and nothing raises an error. Restored after.
func _test_relay_only_start() -> void:
	_begin()
	var tw: RSTwitcher = RS.twitcher
	var relay: RSNivekRelay = RS.nivek_relay
	var s: RSSettings = RS.settings
	var after_start: bool = RS.overlay_active and tw.started and not tw.is_ready and not tw.is_connected_to_twitch \
		and tw.last_connect_error.is_empty() and not tw.eventsub.event.is_connected(tw.on_event) \
		and not tw.twitch_chat.message_received.is_connected(tw._on_chat_message_received)
	var saved_token: String = s.nivek_device_token
	var saved_url: String = s.nivek_relay_url
	var saved_ws: Variant = relay._ws
	s.nivek_device_token = SMOKE_ZERO_DEVICE_TOKEN
	s.nivek_relay_url = "wss://peanutbudderbot.com/api/overlay/connect"
	var reason: String = RSTwitcher.start_skip_reason(s, s.auto_connect or tw.is_authorized)
	var relay_source: bool = relay.is_enabled() and RS.cheer_source() == relay
	tw.start()
	await _physics_frames(2)
	var stays_off: bool = reason.contains("relay-only") and not tw.is_ready and not tw.is_connected_to_twitch \
		and not tw.eventsub.event.is_connected(tw.on_event) and relay._ws == saved_ws
	s.nivek_device_token = saved_token
	s.nivek_relay_url = saved_url
	var restored: bool = not relay.is_enabled() and RS.cheer_source() == tw
	_report("relay_only_start", after_start and relay_source and stays_off and restored,
		"twitch_off_after_start=%s device_token_only:relay_is_cheer_source=%s twitch_stays_off=%s(reason relay-only=%s, no socket opened=%s) restored=%s" % [
		after_start, relay_source, stays_off, reason.contains("relay-only"), relay._ws == saved_ws, restored])


## Channel-point redemptions through the nivek relay (issue #80, step 1), after
## Start. Uses a probe entry in RSCustom.reward_effects (GATE_NONE, removed
## afterwards) to count runs, and the smoke user's RSSummaryMng redeem counts.
## a) RS.redemption_source(): twitcher with no device token (the smoke default)
##    and RSCustom / RSSummaryMng bound to it only; with a dummy device token and
##    relay url (no socket opened: RSNivekRelay.start is not called again) the
##    relay, and rebind_redemption_source (run twice: idempotent) moves both
##    consumers to it; cleared again, back on twitcher.
## b) A "redemption" frame in nivek's exact RedemptionPayload shape (flat
##    user_id, user_login, user_name, reward_id, reward_title, reward_cost,
##    user_input, status; envelope id and ts): RSTwitchEventData fields as sent,
##    field for field the same as RSTwitcher builds from the equivalent Twitch
##    body, relay ids set; the reward runs once and is counted once. A Twitch
##    EventSub redemption while the relay is the source runs nothing and counts
##    nothing (no double firing). Once the relay is off again the Twitch one
##    runs (fallback).
## c) Missing, null and wrongly typed fields: emitted with safe defaults (""/0),
##    a numeric user_id and a string cost are read, a non-object payload is
##    dropped; no error, and every frame advances the cursor.
## e) Replayed (backlog before "ready"), flagged replay and stale (live, ts
##    more than RSCustom.REDEMPTION_MAX_AGE_S older than the newest relay
##    event) redemptions run no effect (redemptions_skipped + 1 each, also via
##    RSCustom.redemption_stale_reason directly; a direct-Twitch event is never
##    refused), are still counted once in RSSummaryMng, and advance the cursor
##    (memory and file).
## f) Dedupe on relay_event_id: the id from b) again, and the replayed id from
##    e) resent live, run nothing (RSCustom.redemption_duplicates) and are not
##    counted again (RSSummaryMng.redemption_duplicates); the cursor still
##    advances. The id is in the paid ledger file ("seen"/"redemption"), and a
##    fresh RSCustom loading a copy of it skips the same id (restart after a
##    crash). An empty id (direct-Twitch path) runs every time. A ledger
##    without "redemption" (older file) loads with none; the summary saves the
##    counted ids ("counted_redemption_ids") and an older summary without the
##    key loads with none.
## d) RSNivekRelay registers no names with RSDiagnostics for any kind (names
##    come from RSUserMng), so a relay redemption from an unseen viewer adds
##    none.
func _test_relay_redemption() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var tw: RSTwitcher = RS.twitcher
	var c: RSCustom = RS.custom
	var mng: RSSummaryMng = RS.summary_mng
	var s: RSSettings = RS.settings
	const TYPE := "channel.channel_points_custom_reward_redemption.add"
	const PROBE := "smoke_redemption_probe"
	const STRANGER := "rso_smoke_redeem_stranger"
	var runs := [0]
	c.reward_effects.add(PROBE, func(_u, _d): runs[0] += 1, false, RSEffects.GATE_NONE)
	var got: Array[RSTwitchEventData] = []
	var grab := func(d: RSTwitchEventData) -> void: got.append(d)
	relay.channel_points_redeemed.connect(grab)
	var bound_to := func(src: Object) -> bool:
		var other: Object = relay if src == tw else tw
		return src.is_connected(&"channel_points_redeemed", c.on_channel_points_redeemed) \
			and src.is_connected(&"channel_points_redeemed", mng._on_channel_points_redeemed) \
			and not other.is_connected(&"channel_points_redeemed", c.on_channel_points_redeemed) \
			and not other.is_connected(&"channel_points_redeemed", mng._on_channel_points_redeemed)

	# --- a) relay off: twitcher ---
	var off_ok: bool = not relay.is_enabled() and RS.redemption_source() == tw and bound_to.call(tw)
	var saved_token: String = s.nivek_device_token
	var saved_url: String = s.nivek_relay_url
	var saved_ws: Variant = relay._ws
	# Live delivery, judged only against this test's own frames.
	var saved_ready: bool = relay._ready_seen
	relay._ready_seen = true
	relay._newest_ts = -1.0
	s.nivek_device_token = SMOKE_ZERO_DEVICE_TOKEN
	s.nivek_relay_url = "wss://peanutbudderbot.com/api/overlay/connect"
	RS.rebind_redemption_source()
	RS.rebind_redemption_source()
	var on_ok: bool = relay.is_enabled() and RS.redemption_source() == relay and bound_to.call(relay) \
		and relay._ws == saved_ws and RS.cheer_source() == relay

	# --- b) nivek's exact shape, relay is the source ---
	var ts := "2026-12-19T12:00:00Z"
	var payload := {
		"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser",
		"reward_id": "smoke-reward-1", "reward_title": PROBE, "reward_cost": 250,
		"user_input": "go on then", "status": "unfulfilled",
	}
	var counts0: Array = _redeem_counts(PROBE)
	var seq := _relay_frame("redemption", payload, ts, "smoke-redeem-msg-1")
	var ran: bool = await _until(func(): return runs[0] == 1, 2.0)
	await _physics_frames(2)
	var d: RSTwitchEventData = got[0] if got.size() == 1 else null
	var fields_ok: bool = d != null and d.type == TYPE and d.user_id == SMOKE_USER_ID and d.username == SMOKE_USER \
		and d.display_name == "RsoSmokeUser" and d.reward_id == "smoke-reward-1" and d.reward_title == PROBE \
		and d.reward_cost == 250 and d.reward_prompt == "" and d.user_input == "go on then" and d.status == "unfulfilled" \
		and d.created_at == ts and d.relay_event_id == "smoke-redeem-msg-1" and d.relay_seq == seq
	var twitch_body := {
		"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser",
		"user_input": "go on then", "status": "unfulfilled", "redeemed_at": ts,
		"reward": {"id": "smoke-reward-1", "title": PROBE, "cost": 250, "prompt": ""},
	}
	var ref := RSTwitchEventData.create_from_event_body(TYPE, twitch_body)
	var same_as_twitch: bool = d != null
	for f: String in ["type", "user_id", "username", "display_name", "user_input", "status", "reward_id",
			"reward_title", "reward_cost", "reward_prompt", "created_at", "is_anonymous", "bits", "message"]:
		if d != null and d.get(f) != ref.get(f):
			same_as_twitch = false
	var counts1: Array = _redeem_counts(PROBE)
	var counted_once: bool = counts1[0] == counts0[0] + 1 and counts1[1] == counts0[1] + 250
	# Twitch also delivers it while the relay is the source: nothing runs.
	_eventsub(TYPE, _reward_body(PROBE))
	await _physics_frames(3)
	var no_double: bool = ran and runs[0] == 1 and _redeem_counts(PROBE) == counts1
	var cursor_b: bool = relay._last_seq == seq

	# --- c) missing / null / wrongly typed fields (still the source) ---
	got.clear()
	var last := _relay_frame("redemption", {})
	last = _relay_frame("redemption", {"user_id": null, "user_login": null, "user_name": null, "reward_id": null,
		"reward_title": null, "reward_cost": null, "user_input": null, "status": null})
	last = _relay_frame("redemption", {"user_id": "not-a-number", "user_login": true, "reward_title": ["x"],
		"reward_cost": {"a": 1}, "status": 3.5, "user_input": {"x": 1}})
	last = _relay_frame("redemption", {"user_id": SMOKE_USER_ID, "user_login": SMOKE_USER, "reward_title": PROBE,
		"reward_cost": "7"})
	_seq += 1
	last = _seq
	relay._on_message(JSON.stringify({"type": "event", "event": {"seq": _seq, "kind": "redemption", "data": "text"}}).to_utf8_buffer())
	var ran_c: bool = await _until(func(): return runs[0] == 2, 2.0)
	await _physics_frames(2)
	var empty_ok: bool = got.size() == 4
	for i in mini(got.size(), 3):
		var e: RSTwitchEventData = got[i]
		if e.type != TYPE or e.user_id != 0 or e.username != "" or e.display_name != "" or e.reward_id != "" \
				or e.reward_title != "" or e.reward_cost != 0 or e.user_input != "" or e.created_at != "":
			empty_ok = false
	var typed_ok: bool = got.size() == 4 and got[3].user_id == SMOKE_USER_ID and got[3].reward_title == PROBE \
		and got[3].reward_cost == 7 and got[2].status == ""
	var counts2: Array = _redeem_counts(PROBE)
	var counted_c: bool = counts2[0] == counts1[0] + 1 and counts2[1] == counts1[1] + 7
	var cursor_c: bool = relay._last_seq == last

	# --- e) replayed / flagged / stale: no effect, counted once, cursor moves ---
	var skipped0: int = c.redemptions_skipped
	var runs_e: int = runs[0]
	var now_t := _slots_time(0)
	relay._ready_seen = false
	var seq_replay := _relay_frame("redemption", payload, now_t, "smoke-redeem-replay-1")
	var cursor_replay: bool = relay._last_seq == seq_replay and _slots_cursor_file() == str(seq_replay)
	relay._ready_seen = true
	var flagged := payload.duplicate()
	flagged["replay"] = true
	var seq_flagged := _relay_frame("redemption", flagged, now_t, "smoke-redeem-flagged-1")
	var cursor_flagged: bool = relay._last_seq == seq_flagged
	relay._newest_ts = Time.get_unix_time_from_system()
	var seq_stale := _relay_frame("redemption", payload, _slots_time(-600), "smoke-redeem-stale-1")
	await _physics_frames(3)
	var cursor_stale: bool = relay._last_seq == seq_stale and _slots_cursor_file() == str(seq_stale)
	var skipped_ok: bool = runs[0] == runs_e and c.redemptions_skipped == skipped0 + 3
	var counts_e: Array = _redeem_counts(PROBE)
	var counted_e: bool = counts_e[0] == counts2[0] + 3 and counts_e[1] == counts2[1] + 750
	var live_ref := RSTwitchEventData.create_from_event_body(TYPE, _reward_body(PROBE))
	var replay_ref := RSTwitchEventData.create_from_event_body(TYPE, _reward_body(PROBE))
	replay_ref.relay_replay = true
	var old_ref := RSTwitchEventData.create_from_event_body(TYPE, _reward_body(PROBE))
	old_ref.relay_ts = 1000.0
	old_ref.relay_newest_ts = 1000.0 + RSCustom.REDEMPTION_MAX_AGE_S + 1.0
	var near_ref := RSTwitchEventData.create_from_event_body(TYPE, _reward_body(PROBE))
	near_ref.relay_ts = 1000.0
	near_ref.relay_newest_ts = 1000.0 + RSCustom.REDEMPTION_MAX_AGE_S - 1.0
	var reason_ok: bool = RSCustom.redemption_stale_reason(live_ref) == "" \
		and RSCustom.redemption_stale_reason(replay_ref) != "" \
		and RSCustom.redemption_stale_reason(old_ref) != "" \
		and RSCustom.redemption_stale_reason(near_ref) == ""
	var e_ok: bool = cursor_replay and cursor_flagged and cursor_stale and skipped_ok and counted_e and reason_ok

	# --- f) dedupe on relay_event_id, persisted in the paid ledger ---
	relay._newest_ts = -1.0
	var cdup0: int = c.redemption_duplicates
	var mdup0: int = mng.redemption_duplicates
	var runs_f: int = runs[0]
	_relay_frame("redemption", payload, now_t, "smoke-redeem-msg-1")
	var seq_dup := _relay_frame("redemption", payload, now_t, "smoke-redeem-replay-1")
	await _physics_frames(3)
	var dup_ok: bool = runs[0] == runs_f and c.redemption_duplicates == cdup0 + 2 \
		and mng.redemption_duplicates == mdup0 + 2 and _redeem_counts(PROBE) == counts_e \
		and relay._last_seq == seq_dup
	var on_disk: Dictionary = RSPaidLedger.read_file(c.paid_ledger_path, c.paid_ledger_tmp_path)
	var ledger_ok: bool = (on_disk["seen"]["redemption"] as Array).has("redemption:smoke-redeem-msg-1") \
		and (on_disk["seen"]["redemption"] as Array).has("redemption:smoke-redeem-replay-1")
	# Restart: a fresh RSCustom on a copy of the ledger (no waiting scares) skips it.
	const COPY_P := "user://smoke_redemption_ledger.json"
	const COPY_TMP := "user://smoke_redemption_ledger.json.tmp"
	_remove_test_file(COPY_P)
	_remove_test_file(COPY_TMP)
	var copy: Dictionary = on_disk.duplicate(true)
	copy["pending"] = []
	RSPaidLedger.write_file(COPY_P, COPY_TMP, copy)
	var c2 := RSCustom.new()
	c2.paid_ledger_path = COPY_P
	c2.paid_ledger_tmp_path = COPY_TMP
	c2._build_effects()
	c2.reward_effects.add(PROBE, func(_u, _d): runs[0] += 1, false, RSEffects.GATE_NONE)
	c2._load_paid_ledger()
	var again := RSTwitchEventData.create_from_event_body(TYPE, _reward_body(PROBE))
	again.relay_event_id = "smoke-redeem-msg-1"
	c2.on_channel_points_redeemed(again)
	var restart_ok: bool = c2.redemption_duplicates == 1 and runs[0] == runs_f
	c2.free()
	_remove_test_file(COPY_P)
	_remove_test_file(COPY_TMP)
	# Older ledger file without "redemption": loads with none.
	_write_test_file(COPY_P, JSON.stringify({"version": 1, "seen": {"paid": ["power_up:x"], "cheer": []}, "pending": []}))
	var old_ledger_ok: bool = (RSPaidLedger.read_file(COPY_P, COPY_TMP)["seen"]["redemption"] as Array).is_empty()
	_remove_test_file(COPY_P)
	# An empty id (direct-Twitch path) is never a duplicate: runs each time.
	c.on_channel_points_redeemed(RSTwitchEventData.create_from_event_body(TYPE, _reward_body(PROBE)))
	c.on_channel_points_redeemed(RSTwitchEventData.create_from_event_body(TYPE, _reward_body(PROBE)))
	var no_id_ok: bool = await _until(func(): return runs[0] == runs_f + 2, 2.0)
	no_id_ok = no_id_ok and c.redemption_duplicates == cdup0 + 2
	# The summary keeps the counted ids; an older summary file loads with none.
	var sdict: Dictionary = JSON.parse_string(JSON.stringify(mng.summary.to_dict()))
	var summary_saved: bool = RSSummaryMng.RSSummary.from_json(sdict).counted_redemptions.has("smoke-redeem-msg-1")
	sdict.erase("counted_redemption_ids")
	var summary_old: bool = RSSummaryMng.RSSummary.from_json(sdict).counted_redemptions.size() == 0
	var f_ok: bool = dup_ok and ledger_ok and restart_ok and old_ledger_ok and no_id_ok and summary_saved and summary_old

	# --- relay off again: back on twitcher, the Twitch path runs ---
	s.nivek_device_token = saved_token
	s.nivek_relay_url = saved_url
	RS.rebind_redemption_source()
	var restored: bool = not relay.is_enabled() and RS.redemption_source() == tw and bound_to.call(tw)
	var runs_fb: int = runs[0]
	_eventsub(TYPE, _reward_body(PROBE))
	var fallback: bool = await _until(func(): return runs[0] == runs_fb + 1, 2.0)
	await _physics_frames(2)
	var counts3: Array = _redeem_counts(PROBE)
	fallback = fallback and counts3[0] == counts_e[0] + 1 and counts3[1] == counts_e[1] + 1

	# --- d) no names registered by the relay (it is not the source now) ---
	var names_ok: bool = true
	if is_instance_valid(RS.diagnostics):
		var names0: PackedStringArray = RS.diagnostics.collect_names()
		got.clear()
		_relay_frame("redemption", {"user_id": "990000077", "user_login": STRANGER, "user_name": "RsoSmokeStranger",
			"reward_title": PROBE, "reward_cost": 1})
		await _physics_frames(2)
		var names1: PackedStringArray = RS.diagnostics.collect_names()
		names_ok = got.size() == 1 and runs[0] == runs_fb + 1 and names1.size() == names0.size() \
			and not names1.has(STRANGER) and not names1.has("RsoSmokeStranger")

	relay.channel_points_redeemed.disconnect(grab)
	c.reward_effects._entries.erase(PROBE)
	relay._ready_seen = saved_ready
	relay._newest_ts = -1.0
	var ok: bool = off_ok and on_ok and fields_ok and same_as_twitch and counted_once and no_double and cursor_b \
		and ran_c and empty_ok and typed_ok and counted_c and cursor_c and e_ok and f_ok and restored and fallback \
		and names_ok
	_report("relay_redemption", ok,
		"source_off=twitcher:%s source_on=relay+rebound:%s fields=%s same_as_twitch=%s counted_once=%s no_double_fire=%s cursor=%s/%s missing_fields_safe=%s typed=%s counted_c=%s replay_skipped(cursor=%s/%s/%s skipped=%s counted_once=%s reason=%s) dedupe(dup=%s ledger=%s restart=%s old_ledger=%s no_id_runs=%s summary_saved=%s summary_old=%s) restored=%s twitch_fallback=%s no_names=%s runs=%d" % [
		off_ok, on_ok, fields_ok, same_as_twitch, counted_once, no_double, cursor_b, cursor_c, empty_ok, typed_ok,
		counted_c, cursor_replay, cursor_flagged, cursor_stale, skipped_ok, counted_e, reason_ok,
		dup_ok, ledger_ok, restart_ok, old_ledger_ok, no_id_ok, summary_saved, summary_old,
		restored, fallback, names_ok, runs[0]])


## Follows through the nivek relay (#80, next step after redemptions), after
## Start (subs, gift batches, resubs and raids: _test_relay_sub_raid). Counts
## RSCustom.follow_alerted (follows that went on to their alert) and the smoke
## user's RSSummaryMng sub / raid counts; alerts and names are off so nothing
## renders. Dummy device token and relay url, no socket (_follow_test_setup).
## a) RS.follow_source(): twitcher with no device token; RSCustom is bound to
##    RS.followed only and the router to both sources' followed, and subs and
##    raids to RSMain's sub / raid router (_follow_router_wired). With the
##    relay configured and a ready frame confirming every type: the relay, with
##    no rebind and no socket.
## b) A follow frame in nivek's exact FollowPayload shape gives RSTwitchEventData
##    equal field for field to what RSTwitcher builds from the Twitch body, with
##    the relay ids set; alerted once.
## c) Twitcher's copy of the same follow while the relay owns follows: paired
##    with the relay's copy and dropped (follow_cross_dupes), not alerted again.
## d) With every type confirmed, relay subscribe / raid frames are counted once
##    and Twitcher's copies of the same sub and raid are dropped by the router
##    (sub_raid_cross_dupes); sub_gift / resub are emitted by the relay but
##    alert and count nothing; the cursor advances; no follow is emitted.
## e) A replayed follow (backlog before "ready") is dropped by the router
##    (Twitcher owned follows then); flagged replay and stale (> 60 s older than
##    the newest relay event) ones show no alert (follow_skipped + 2; also
##    RSCustom.follow_stale_reason directly, a direct-Twitch event is never
##    refused); the cursor advances (memory and file).
## f) Dedupe on relay_event_id: the ids from b) and e) again show nothing
##    (follow_duplicates). The ids are in the paid ledger ("seen"/"follow"); a
##    fresh RSCustom on a copy skips them; a ledger without "follow" loads with
##    none. An empty id (direct-Twitch path) is never a duplicate.
## g) Malformed: a non-object payload or a nameless follow is dropped
##    (follow_invalid, nothing emitted); wrongly typed fields with a name read
##    safe defaults; every frame advances the cursor.
## h) Relay off again: back on twitcher, a Twitch follow is alerted (fallback)
##    and a relay follow is dropped.
func _test_relay_follow() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var tw: RSTwitcher = RS.twitcher
	var c: RSCustom = RS.custom
	var off_ok: bool = not relay.is_enabled() and RS.follow_source() == tw and _follow_router_wired()
	var saved := _follow_test_setup()
	var got: Array[RSTwitchEventData] = []
	var grab := func(d: RSTwitchEventData) -> void: got.append(d)
	relay.followed.connect(grab)

	# --- a) relay on, every type confirmed ---
	var saved_ws: Variant = relay._ws
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	relay._newest_ts = -1.0
	var on_ok: bool = relay.is_enabled() and RS.follow_source() == relay and _follow_router_wired() \
		and relay._ws == saved_ws

	# --- b) nivek's exact shape, parity with Twitcher ---
	var now_t := _slots_time(0)
	var uid := str(SMOKE_USER_ID)
	var follow_p := _follow_body("2026-12-19T11:59:58Z")
	var alerted0: int = c.follow_alerted
	var seq_f := _relay_frame("follow", follow_p, now_t, "smoke-follow-1")
	await _physics_frames(2)
	var parity_bad: Array[String] = []
	if got.size() == 1:
		var d: RSTwitchEventData = got[0]
		var ref := RSTwitchEventData.create_from_event_body("channel.follow", follow_p.merged({
			"broadcaster_user_id": "1", "broadcaster_user_login": "b", "broadcaster_user_name": "B"}))
		for f: String in ["type", "user_id", "username", "display_name", "followed_at", "created_at"]:
			if d.get(f) != ref.get(f):
				parity_bad.append("%s=%s/%s" % [f, d.get(f), ref.get(f)])
		if d.relay_event_id != "smoke-follow-1" or d.relay_seq != seq_f or d.relay_replay:
			parity_bad.append("relay_ids")
	else:
		parity_bad.append("emitted=%d" % got.size())
	var b_fields: bool = got.size() == 1 and got[0].followed_at == "2026-12-19T11:59:58Z" \
		and got[0].user_id == SMOKE_USER_ID
	var b_ok: bool = parity_bad.is_empty() and b_fields and c.follow_alerted == alerted0 + 1 and relay._last_seq == seq_f

	# --- c) Twitcher's copy of the same follow while the relay owns follows ---
	var tdup0: int = RS.follow_cross_dupes["twitch"]
	_eventsub("channel.follow", follow_p)
	await _physics_frames(2)
	var no_double: bool = c.follow_alerted == alerted0 + 1 and RS.follow_cross_dupes["twitch"] == tdup0 + 1

	# --- d) subs, gift batches, resubs and raids through the relay ---
	got.clear()
	RS.clear_sub_raid_dedupe()
	var counts_d0: Array = _sub_raid_counts()
	var tw_dupes0: int = RS.sub_raid_cross_dupes["twitch"]
	var alerted_d0: int = c.follow_alerted
	var sub_p := {"user_id": uid, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser", "tier": "1000", "is_gift": true}
	var raid_p := {"from_broadcaster_user_id": uid, "from_broadcaster_user_login": SMOKE_USER,
		"from_broadcaster_user_name": "RsoSmokeUser", "viewers": 9001}
	_relay_frame("subscribe", sub_p, now_t, "smoke-relay-sub")
	_relay_frame("sub_gift", {"user_id": "990000055", "user_login": "rso_smoke_gifter", "user_name": "RsoSmokeGifter",
		"is_anonymous": false, "tier": "1000", "total": 3}, now_t, "smoke-relay-gift")
	_relay_frame("resub", {"user_id": uid, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser", "tier": "1000",
		"message": "two years!", "cumulative_months": 24}, now_t, "smoke-relay-resub")
	var seq_d := _relay_frame("raid", raid_p, now_t, "smoke-relay-raid")
	await _physics_frames(2)
	var no_signals: bool = relay.has_signal("subscribed") and relay.has_signal("raided") \
		and relay.has_signal("sub_gifted") and relay.has_signal("resubscribed")
	var relay_skipped: bool = got.is_empty() and c.follow_alerted == alerted_d0 \
		and _sub_raid_counts() == [counts_d0[0] + 1, counts_d0[1] + 1] and relay._last_seq == seq_d \
		and _slots_cursor_file() == str(seq_d)
	_eventsub("channel.subscribe", sub_p)
	_eventsub("channel.raid", raid_p)
	await _physics_frames(2)
	var twitch_counts: bool = _sub_raid_counts() == [counts_d0[0] + 1, counts_d0[1] + 1] \
		and RS.sub_raid_cross_dupes["twitch"] == tw_dupes0 + 2
	RS.clear_sub_raid_dedupe()
	var d_ok: bool = no_signals and relay_skipped and twitch_counts

	# --- e) replayed / flagged / stale ---
	RS.clear_follow_dedupe()
	var skipped0: int = c.follow_skipped
	var alerted_e0: int = c.follow_alerted
	var relay_dropped0: int = RS.follow_dropped["relay"]
	relay._ready_seen = false
	var seq_replay := _relay_frame("follow", _follow_body("2026-12-19T11:59:40Z"), now_t, "smoke-follow-replay")
	var cursor_replay: bool = relay._last_seq == seq_replay and _slots_cursor_file() == str(seq_replay)
	var replay_dropped: bool = RS.follow_dropped["relay"] == relay_dropped0 + 1
	relay._ready_seen = true
	var flagged := _follow_body("2026-12-19T11:59:41Z")
	flagged["backfill"] = true
	var seq_flagged := _relay_frame("follow", flagged, now_t, "smoke-follow-flagged")
	relay._newest_ts = Time.get_unix_time_from_system()
	var seq_stale := _relay_frame("follow", _follow_body("2026-12-19T11:59:42Z"), _slots_time(-600), "smoke-follow-stale")
	await _physics_frames(2)
	var cursor_e: bool = cursor_replay and relay._last_seq == seq_stale and _slots_cursor_file() == str(seq_stale) \
		and seq_flagged < seq_stale
	var skipped_ok: bool = replay_dropped and c.follow_skipped == skipped0 + 2 and c.follow_alerted == alerted_e0
	var live_ref := RSTwitchEventData.create_from_event_body("channel.follow", follow_p)
	var replay_ref := RSTwitchEventData.create_from_event_body("channel.follow", follow_p)
	replay_ref.relay_replay = true
	var old_ref := RSTwitchEventData.create_from_event_body("channel.follow", follow_p)
	old_ref.relay_ts = 1000.0
	old_ref.relay_newest_ts = 1000.0 + RSCustom.FOLLOW_MAX_AGE_S + 1.0
	var near_ref := RSTwitchEventData.create_from_event_body("channel.follow", follow_p)
	near_ref.relay_ts = 1000.0
	near_ref.relay_newest_ts = 1000.0 + RSCustom.FOLLOW_MAX_AGE_S - 1.0
	var reason_ok: bool = RSCustom.follow_stale_reason(live_ref) == "" \
		and RSCustom.follow_stale_reason(replay_ref) != "" \
		and RSCustom.follow_stale_reason(old_ref) != "" \
		and RSCustom.follow_stale_reason(near_ref) == ""
	var e_ok: bool = cursor_e and skipped_ok and reason_ok

	# --- f) dedupe on relay_event_id, persisted ---
	RS.clear_follow_dedupe()
	relay._newest_ts = -1.0
	var cdup0: int = c.follow_duplicates
	var alerted_f0: int = c.follow_alerted
	_relay_frame("follow", follow_p, now_t, "smoke-follow-1")
	_relay_frame("follow", flagged, now_t, "smoke-follow-flagged")
	var seq_dup := _relay_frame("follow", _follow_body("2026-12-19T11:59:42Z"), now_t, "smoke-follow-stale")
	await _physics_frames(2)
	# The pre-ready replay from e) was dropped by the router, so its id was
	# never recorded.
	var dup_ok: bool = c.follow_alerted == alerted_f0 and c.follow_duplicates == cdup0 + 3 and relay._last_seq == seq_dup
	var on_disk: Dictionary = RSPaidLedger.read_file(c.paid_ledger_path, c.paid_ledger_tmp_path)
	var follow_ids: Array = on_disk["seen"]["follow"]
	var ledger_ok: bool = follow_ids.has("follow:smoke-follow-1") and follow_ids.has("follow:smoke-follow-stale") \
		and not follow_ids.has("follow:smoke-follow-replay")
	const COPY_P := "user://smoke_follow_ledger.json"
	const COPY_TMP := "user://smoke_follow_ledger.json.tmp"
	_remove_test_file(COPY_P)
	_remove_test_file(COPY_TMP)
	var copy: Dictionary = on_disk.duplicate(true)
	copy["pending"] = []
	RSPaidLedger.write_file(COPY_P, COPY_TMP, copy)
	var c2 := RSCustom.new()
	c2.paid_ledger_path = COPY_P
	c2.paid_ledger_tmp_path = COPY_TMP
	c2._build_effects()
	c2._load_paid_ledger()
	var again := RSTwitchEventData.create_from_event_body("channel.follow", follow_p)
	again.relay_event_id = "smoke-follow-1"
	var restart_ok: bool = c2._follow_refused(again) and c2.follow_duplicates == 1
	c2.free()
	_remove_test_file(COPY_P)
	_remove_test_file(COPY_TMP)
	_write_test_file(COPY_P, JSON.stringify({"version": 1, "seen": {"paid": [], "cheer": [], "redemption": ["redemption:x"]}, "pending": []}))
	var old_read: Dictionary = RSPaidLedger.read_file(COPY_P, COPY_TMP)
	var old_ledger_ok: bool = (old_read["seen"]["follow"] as Array).is_empty() \
		and old_read["seen"]["redemption"] == ["redemption:x"]
	_remove_test_file(COPY_P)
	var no_id_alerted0: int = c.follow_alerted
	c.on_followed(RSTwitchEventData.create_from_event_body("channel.follow", follow_p))
	c.on_followed(RSTwitchEventData.create_from_event_body("channel.follow", follow_p))
	var no_id_ok: bool = c.follow_alerted == no_id_alerted0 + 2 and c.follow_duplicates == cdup0 + 3
	var f_ok: bool = dup_ok and ledger_ok and restart_ok and old_ledger_ok and no_id_ok

	# --- g) malformed payloads ---
	got.clear()
	RS.clear_follow_dedupe()
	var invalid0: int = relay.follow_invalid
	var alerted_g0: int = c.follow_alerted
	var bad_payloads: Array = ["text", [1, 2], null, {"user_id": uid, "followed_at": now_t},
		{"user_login": "", "user_name": "  "}, {"user_login": null, "user_name": {"a": 1}}]
	var last_g := 0
	for bp: Variant in bad_payloads:
		_seq += 1
		last_g = _seq
		relay._on_message(JSON.stringify({"type": "event", "event": {"seq": _seq, "kind": "follow", "data": bp, "ts": now_t}}).to_utf8_buffer())
	var invalid_ok: bool = relay.follow_invalid == invalid0 + bad_payloads.size() and got.is_empty() \
		and relay._last_seq == last_g
	# Wrongly typed fields with a name: safe defaults, still emitted.
	_relay_frame("follow", {"user_id": "not-a-number", "user_login": "rso_smoke_typed", "user_name": null}, now_t)
	var seq_typed := _relay_frame("follow", {"user_id": SMOKE_USER_ID, "user_login": SMOKE_USER, "followed_at": true}, now_t)
	await _physics_frames(2)
	var typed_ok: bool = got.size() == 2
	if typed_ok:
		typed_ok = got[0].user_id == 0 and got[0].display_name == "" and got[0].username == "rso_smoke_typed" \
			and got[1].user_id == SMOKE_USER_ID and got[1].followed_at == ""
	var body_ok: bool = not RSNivekRelay.follow_event_body({"user_login": "x"}).has("user_id") \
		and RSNivekRelay.follow_event_body({"user_login": "x"})["followed_at"] == "" \
		and RSNivekRelay.follow_event_body({"user_name": "X", "user_id": "12"})["user_id"] == "12" \
		and RSNivekRelay.follow_event_body("x").is_empty()
	var g_ok: bool = invalid_ok and typed_ok and body_ok and relay._last_seq == seq_typed \
		and c.follow_alerted == alerted_g0 + 2

	# --- h) relay off again: back on twitcher ---
	RS.clear_follow_dedupe()
	var s: RSSettings = RS.settings
	s.nivek_device_token = saved["token"]
	s.nivek_relay_url = saved["url"]
	var restored: bool = not relay.is_enabled() and RS.follow_source() == tw and _follow_router_wired()
	var alerted_h0: int = c.follow_alerted
	_eventsub("channel.follow", _follow_body("2026-12-19T11:59:59Z"))
	await _physics_frames(2)
	var fallback: bool = c.follow_alerted == alerted_h0 + 1
	var relay_dropped_h: int = RS.follow_dropped["relay"]
	_relay_frame("follow", _follow_body("2026-12-19T12:00:01Z"), _slots_time(0), "smoke-follow-after-off")
	await _physics_frames(1)
	fallback = fallback and c.follow_alerted == alerted_h0 + 1 and RS.follow_dropped["relay"] == relay_dropped_h + 1

	relay.followed.disconnect(grab)
	_follow_test_restore(saved)
	var ok: bool = off_ok and on_ok and b_ok and no_double and d_ok and e_ok and f_ok and g_ok and restored and fallback
	_report("relay_follow", ok,
		"source_off=twitcher:%s source_on=relay:%s parity=%s(%s) fields=%s no_double_fire=%s subs_raids(relay_signals=%s relay_counted=%s twitch_copy_dropped=%s) replay_skipped(cursor=%s skipped=%s reason=%s) dedupe(dup=%s ledger=%s restart=%s old_ledger=%s no_id=%s) malformed(invalid=%s typed=%s body=%s) restored=%s twitch_fallback=%s" % [
		off_ok, on_ok, parity_bad.is_empty(), ",".join(parity_bad), b_fields, no_double,
		no_signals, relay_skipped, twitch_counts, cursor_e, skipped_ok, reason_ok,
		dup_ok, ledger_ok, restart_ok, old_ledger_ok, no_id_ok, invalid_ok, typed_ok, body_ok, restored, fallback])


## The smoke user's follow as a Twitch EventSub body (the relay frames use the
## same body as nivek's flat FollowPayload).
func _follow_body(followed_at: String) -> Dictionary:
	return {"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser", "followed_at": followed_at}


## Alerts and names off, a dummy device token and relay url (the relay counts
## as configured; no socket is opened), a fresh follow dedupe window. Returns
## what _follow_test_restore puts back.
func _follow_test_setup() -> Dictionary:
	var s: RSSettings = RS.settings
	var saved := {"names": s.names_on_screen_enabled, "alerts": s.event_alerts_enabled,
		"token": s.nivek_device_token, "url": s.nivek_relay_url, "relay": _goal_relay_save()}
	s.names_on_screen_enabled = false
	s.event_alerts_enabled = false
	s.nivek_device_token = SMOKE_ZERO_DEVICE_TOKEN
	s.nivek_relay_url = "wss://peanutbudderbot.com/api/overlay/connect"
	RS.clear_follow_dedupe()
	RS.clear_sub_raid_dedupe()
	return saved


func _follow_test_restore(saved: Dictionary) -> void:
	var s: RSSettings = RS.settings
	RS.clear_follow_dedupe()
	RS.clear_sub_raid_dedupe()
	_goal_relay_restore(saved["relay"])
	RS.nivek_relay._newest_ts = -1.0
	s.nivek_device_token = saved["token"]
	s.nivek_relay_url = saved["url"]
	s.names_on_screen_enabled = saved["names"]
	s.event_alerts_enabled = saved["alerts"]
	RS._sync_follow_owner()
	RS._sync_sub_raid_owners()


## A relay reconnect offline: what _on_open resets, then a ready frame with
## `types` as enabled_subscription_types (null: the field is left out, as an
## older nivek such as dbbad0e sends it).
func _relay_ready(types: Variant = null) -> void:
	var relay: RSNivekRelay = RS.nivek_relay
	relay._reset_connection_state()
	var frame := {"type": "ready"}
	if typeof(types) != TYPE_NIL:
		frame["enabled_subscription_types"] = types
	relay._on_message(JSON.stringify(frame).to_utf8_buffer())


## A live `subscriptions` frame from nivek (PR #315): `types` as
## enabled_subscription_types (null: the field is left out).
func _relay_subscriptions(types: Variant) -> void:
	var frame := {"type": "subscriptions"}
	if typeof(types) != TYPE_NIL:
		frame["enabled_subscription_types"] = types
	RS.nivek_relay._on_message(JSON.stringify(frame).to_utf8_buffer())


## True when RSMain's follow router listens to both sources' followed and to
## the relay's ownership signals, RSCustom is bound to RS.followed only (never
## to RSTwitcher.followed or RSNivekRelay.followed directly), and subs and
## raids (alerts and summary counts) are bound to RSMain's sub / raid router,
## which listens to both sources (_sub_raid_router_wired).
func _follow_router_wired() -> bool:
	var tw: RSTwitcher = RS.twitcher
	var relay: RSNivekRelay = RS.nivek_relay
	var c: RSCustom = RS.custom
	var mng: RSSummaryMng = RS.summary_mng
	return tw.followed.is_connected(RS._on_twitch_followed) and relay.followed.is_connected(RS._on_relay_followed) \
		and relay.status_changed.is_connected(RS._sync_follow_owner) \
		and relay.enabled_subscription_types_changed.is_connected(RS._on_relay_subscription_types_changed) \
		and RS.followed.is_connected(c.on_followed) and not tw.followed.is_connected(c.on_followed) \
		and not relay.followed.is_connected(c.on_followed) \
		and RS.subscribed.is_connected(c.on_subscribed) and RS.raided.is_connected(c.on_raided) \
		and RS.subscribed.is_connected(mng._on_subscribed) and RS.raided.is_connected(mng._on_raided) \
		and _sub_raid_router_wired()


## True when RSMain's sub / raid router listens to all four signals on both
## sources and to the relay's ownership signals, and no consumer is bound to a
## source directly (only to RS.subscribed / RS.raided).
func _sub_raid_router_wired() -> bool:
	var tw: RSTwitcher = RS.twitcher
	var relay: RSNivekRelay = RS.nivek_relay
	var c: RSCustom = RS.custom
	var mng: RSSummaryMng = RS.summary_mng
	for sig: StringName in RSNivekRelay.SUB_RAID_SIGNALS.values():
		if not tw.is_connected(sig, RS._on_twitch_sub_raid) or not relay.is_connected(sig, RS._on_relay_sub_raid):
			return false
	return relay.status_changed.is_connected(RS._sync_sub_raid_owners) \
		and relay.enabled_subscription_types_changed.is_connected(RS._on_relay_types_changed_sub_raid) \
		and not tw.subscribed.is_connected(c.on_subscribed) and not tw.raided.is_connected(c.on_raided) \
		and not relay.subscribed.is_connected(c.on_subscribed) and not relay.raided.is_connected(c.on_raided) \
		and not tw.subscribed.is_connected(mng._on_subscribed) and not relay.raided.is_connected(mng._on_raided)


## Sends the smoke user's follow from both sources (a live relay frame with a
## fresh id, then the same Twitch EventSub event) in a fresh dedupe window and
## returns "" when follow_source() was `want` ("relay" / "twitch") and the
## follow was alerted exactly once, passed on from `want`; else what went wrong.
func _follow_send_both(tag: String, want: String) -> String:
	var relay: RSNivekRelay = RS.nivek_relay
	var c: RSCustom = RS.custom
	var other := "twitch" if want == "relay" else "relay"
	var want_src: Object = RS.twitcher
	if want == "relay":
		want_src = relay
	var src_ok: bool = RS.follow_source() == want_src
	var alerted0: int = c.follow_alerted
	var routed0: int = RS.follow_routed[want]
	var routed_other0: int = RS.follow_routed[other]
	RS.clear_follow_dedupe()
	relay._newest_ts = -1.0
	var body := _follow_body("2026-12-19T11:59:58Z")
	_relay_frame("follow", body, _slots_time(0), "smoke-%s" % tag)
	_eventsub("channel.follow", body)
	await _physics_frames(2)
	var once: bool = c.follow_alerted == alerted0 + 1 and RS.follow_routed[want] == routed0 + 1 \
		and RS.follow_routed[other] == routed_other0
	if src_ok and once:
		return ""
	return "%s(want=%s src=%s once=%s)" % [tag, want, src_ok, once]


## Relay / Twitcher ownership of follows (nivek PR #315), after Start, with a
## dummy device token and relay url (no socket). Each scenario simulates a
## reconnect plus a ready frame (_relay_ready), then sends the follow from
## BOTH sources and checks it is alerted once, from the expected owner
## (RS.follow_source(), RS.follow_routed):
## - all: every type confirmed -> relay. A sub and a raid sent from both
##   sources are counted once (the relay's copy).
## - follow_only: only channel.follow -> relay.
## - no_follow: every type but channel.follow (nivek got a 403 on it) ->
##   Twitcher.
## - absent: no enabled_subscription_types (older nivek, dbbad0e) -> Twitcher;
##   an empty list, a string, or junk entries likewise.
## - lifecycle: before ready (reset), after the socket closes (_on_closed) and
##   with the relay unconfigured -> Twitcher; the parsed set is cleared on
##   close and reconnect, and enabled_subscription_types() reports it sorted.
func _test_relay_follow_gating() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var tw: RSTwitcher = RS.twitcher
	var saved := _follow_test_setup()
	var wired: bool = _follow_router_wired()
	var bad: Array[String] = []
	var note := func(r: String) -> void:
		if not r.is_empty():
			bad.append(r)

	# --- all types confirmed; subs and raids from the relay, once ---
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	note.call(await _follow_send_both("gate-all", "relay"))
	var uid := str(SMOKE_USER_ID)
	var sub_p := {"user_id": uid, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser", "tier": "1000", "is_gift": false}
	var raid_p := {"from_broadcaster_user_id": uid, "from_broadcaster_user_login": SMOKE_USER,
		"from_broadcaster_user_name": "RsoSmokeUser", "viewers": 3}
	var counts0: Array = _sub_raid_counts()
	var relay_routed0: int = RS.sub_raid_routed["relay"]
	RS.clear_sub_raid_dedupe()
	_relay_frame("subscribe", sub_p, _slots_time(0), "smoke-gate-sub")
	_relay_frame("raid", raid_p, _slots_time(0), "smoke-gate-raid")
	_eventsub("channel.subscribe", sub_p)
	_eventsub("channel.raid", raid_p)
	await _physics_frames(2)
	var subs_raids_ok: bool = RS.sub_raid_routed["relay"] == relay_routed0 + 2 \
		and _sub_raid_counts() == [counts0[0] + 1, counts0[1] + 1]
	RS.clear_sub_raid_dedupe()
	var all_ok: bool = bad.is_empty() and subs_raids_ok

	# --- only channel.follow ---
	_relay_ready(["channel.follow"])
	note.call(await _follow_send_both("gate-follow-only", "relay"))
	var follow_only_ok: bool = bad.is_empty()

	# --- every type but channel.follow ---
	var no_follow: Array = SMOKE_ALL_SUB_TYPES.duplicate()
	no_follow.erase("channel.follow")
	_relay_ready(no_follow)
	note.call(await _follow_send_both("gate-no-follow", "twitch"))
	var no_follow_ok: bool = bad.is_empty() and not relay.handles_follows()

	# --- field absent (older nivek), empty, wrong type, junk ---
	_relay_ready(null)
	note.call(await _follow_send_both("gate-absent", "twitch"))
	var junk_ok := true
	for junk: Variant in [[], "channel.follow", {"channel.follow": true}, [1, null, " ", ["channel.follow"]]]:
		_relay_ready(junk)
		if RS.follow_source() != tw:
			junk_ok = false
	var parsed: Dictionary = RSNivekRelay.parse_enabled_subscription_types(
		{"enabled_subscription_types": [" channel.raid ", 7, "", "channel.follow"]})
	junk_ok = junk_ok and parsed.size() == 2 and parsed.has("channel.raid") and parsed.has("channel.follow") \
		and RSNivekRelay.parse_enabled_subscription_types({}).is_empty() \
		and RSNivekRelay.parse_enabled_subscription_types({"enabled_subscription_types": null}).is_empty()
	var absent_ok: bool = bad.is_empty() and junk_ok

	# --- lifecycle: helpers, close, reconnect before ready, unconfigured ---
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	var types_ok: bool = relay.enabled_subscription_types().size() == SMOKE_ALL_SUB_TYPES.size() \
		and relay.enabled_subscription_types()[0] == "channel.channel_points_custom_reward_redemption.add" \
		and relay.handles_follows()
	relay._on_closed()
	var closed_ok: bool = relay.enabled_subscription_types().is_empty() and not relay.handles_follows()
	note.call(await _follow_send_both("gate-closed", "twitch"))
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	relay._reset_connection_state()
	var reconnect_ok: bool = relay.enabled_subscription_types().is_empty() and not relay.is_ready()
	note.call(await _follow_send_both("gate-before-ready", "twitch"))
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	var s: RSSettings = RS.settings
	s.nivek_device_token = saved["token"]
	s.nivek_relay_url = saved["url"]
	var unconfigured_ok: bool = relay.is_enabled() or RS.follow_source() == tw
	var lifecycle_ok: bool = bad.is_empty() and types_ok and closed_ok and reconnect_ok and unconfigured_ok

	_follow_test_restore(saved)
	var ok: bool = wired and all_ok and follow_only_ok and no_follow_ok and absent_ok and lifecycle_ok
	_report("relay_follow_gating", ok,
		"router_wired=%s all=relay:%s(subs_raids_relay_once=%s) follow_only=relay:%s no_follow=twitch:%s absent=twitch:%s(junk=%s) lifecycle=%s(types=%s closed=%s reconnect=%s unconfigured=%s) bad=[%s]" % [
		wired, all_ok, subs_raids_ok, follow_only_ok, no_follow_ok, absent_ok, junk_ok, lifecycle_ok,
		types_ok, closed_ok, reconnect_ok, unconfigured_ok, ",".join(bad)])


## Live `subscriptions` frames (nivek PR #315): nivek pushes its complete
## enabled set (enabled_subscription_types, the same field as the ready frame)
## whenever it changes mid-stream. Dummy token and relay url, no socket; the
## relay starts ready with every type.
## - revoke: a frame without channel.follow -> follows fall back to Twitcher at
##   once (the next follow, sent from both sources, is alerted once from
##   Twitcher); enabled_subscription_types_changed fires once with the new set.
## - enable: a frame with every type again -> follows back on the relay.
## - untouched: neither frame moves the seq, the cursor (memory and file),
##   _conn_seq, _newest_ts or ready; subscriptions_updates counts them.
## - same set again: applied (counted) but no changed signal.
## - invalid: no field / a string -> ignored (subscriptions_invalid), the set
##   kept.
## - before ready: a frame on a fresh connection is stored but the relay owns
##   follows only once ready; a ready frame without the field keeps that set,
##   one with the field replaces it.
func _test_relay_subscriptions_frame() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var tw: RSTwitcher = RS.twitcher
	var saved := _follow_test_setup()
	var changes: Array = []
	var on_change := func(types: PackedStringArray) -> void: changes.append(types)
	relay.enabled_subscription_types_changed.connect(on_change)

	_relay_ready(SMOKE_ALL_SUB_TYPES)
	var bad: Array[String] = []
	var note := func(r: String) -> void:
		if not r.is_empty():
			bad.append(r)
	note.call(await _follow_send_both("subsframe-start", "relay"))
	# State a `subscriptions` frame must never touch.
	var snap := func() -> Array:
		return [relay._last_seq, _slots_cursor_file(), relay._conn_seq, relay._newest_ts, relay._ready_seen,
			relay._replayed_slots.size(), relay._replayed_roulette.size()]
	var before: Array = snap.call()
	var upd0: int = relay.subscriptions_updates
	changes.clear()

	# --- revoke channel.follow ---
	var revoked: Array = SMOKE_ALL_SUB_TYPES.duplicate()
	revoked.erase("channel.follow")
	_relay_subscriptions(revoked)
	var first_change := PackedStringArray()
	if changes.size() == 1:
		first_change = changes[0]
	var revoke_state: bool = snap.call() == before and relay.subscriptions_updates == upd0 + 1 \
		and not relay.handles_follows() and changes.size() == 1 and first_change.size() == revoked.size() \
		and not first_change.has("channel.follow")
	note.call(await _follow_send_both("subsframe-revoke", "twitch"))
	var revoke_ok: bool = revoke_state and bad.is_empty()

	# --- enable everything again ---
	before = snap.call()
	_relay_subscriptions(SMOKE_ALL_SUB_TYPES)
	var enable_state: bool = snap.call() == before and relay.subscriptions_updates == upd0 + 2 \
		and changes.size() == 2 and relay.handles_follows()
	note.call(await _follow_send_both("subsframe-enable", "relay"))
	var enable_ok: bool = enable_state and bad.is_empty()

	# --- the same set again: applied, no change signal ---
	_relay_subscriptions(SMOKE_ALL_SUB_TYPES)
	var same_ok: bool = relay.subscriptions_updates == upd0 + 3 and changes.size() == 2

	# --- invalid frames: ignored, set kept ---
	var inv0: int = relay.subscriptions_invalid
	before = snap.call()
	_relay_subscriptions(null)
	_relay_subscriptions("channel.follow")
	var invalid_ok: bool = relay.subscriptions_invalid == inv0 + 2 and relay.subscriptions_updates == upd0 + 3 \
		and changes.size() == 2 and snap.call() == before \
		and relay.enabled_subscription_types().size() == SMOKE_ALL_SUB_TYPES.size()

	# --- before ready: stored, ownership waits for ready ---
	relay._reset_connection_state()
	_relay_subscriptions(SMOKE_ALL_SUB_TYPES)
	var pre_ready: bool = relay._enabled_subscription_types_known and not relay.is_ready() \
		and RS.follow_source() == tw
	relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())
	var ready_keeps: bool = relay.is_ready() and RS.follow_source() == relay
	relay._on_message(JSON.stringify({"type": "ready", "enabled_subscription_types": ["channel.raid"]}).to_utf8_buffer())
	var ready_replaces: bool = RS.follow_source() == tw
	var before_ready_ok: bool = pre_ready and ready_keeps and ready_replaces

	relay.enabled_subscription_types_changed.disconnect(on_change)
	_follow_test_restore(saved)
	var ok: bool = revoke_ok and enable_ok and same_ok and invalid_ok and before_ready_ok
	_report("relay_subscriptions_frame", ok,
		"revoke=twitch_fallback:%s(state=%s) enable=relay:%s(state=%s) same_set=%s invalid=%s before_ready=%s(stored=%s ready_keeps=%s ready_replaces=%s) bad=[%s]" % [
		revoke_ok, revoke_state, enable_ok, enable_state, same_ok, invalid_ok, before_ready_ok,
		pre_ready, ready_keeps, ready_replaces, ",".join(bad)])


## Cross-source dedupe and handover of follows around an ownership switch
## (RSMain._route_follow, _sync_follow_owner, _hand_over_follows). Dummy token
## and relay url, no socket; alerts and names off. Every follow passed on is
## captured from RS.followed; each scenario must show the follow exactly once,
## never lost, and never alert a relay copy RSCustom refuses (follow_skipped
## unchanged).
## - switch: Twitcher's copy before ready (shown), the relay's live copy after
##   ready -> dropped (follow_cross_dupes relay +1).
## - revoke: the relay's copy (shown), a `subscriptions` frame revokes
##   channel.follow, Twitcher's copy -> dropped (follow_cross_dupes twitch +1).
## - repeats: two follows by different users from the relay (owner), then
##   Twitcher's copies of both -> 2 shown; two follows by one user (different
##   followed_at) from Twitcher as owner -> 2 more shown.
## - backlog_then_twitch_after_ready: the relay's replayed copy (pre-ready
##   backlog, dropped), ready, Twitcher's copy (not the owner) -> shown as
##   Twitcher's copy (follow_rescued twitch +1): the relay sends it only in its
##   backlog and won't send it again.
## - backlog_then_twitch_before_ready / twitch_then_backlog: Twitcher's copy as
##   owner and the relay's replayed copy, either order -> shown once.
## - closed: Twitcher's copy dropped while the relay owned follows, the relay
##   closes -> Twitcher's copy shown at once (follow_handed_over twitch +1);
##   the relay's replayed copy after the reconnect is dropped.
## - revoked_never_sent: Twitcher's copy dropped while the relay owned follows,
##   a revocation, the relay never sends its copy -> shown at once; enabling
##   and revoking again doesn't show it twice; the relay's late copy dropped.
## - no_signal: Twitcher's copy dropped, the relay resets without a signal, its
##   replayed copy's arrival hands follows over first -> Twitcher's copy shown,
##   the replayed one dropped.
## - safety_net: as no_signal, with the handover pretended to have run -> the
##   replayed relay copy pairs with Twitcher's undelivered copy, which is
##   passed on instead (follow_rescued twitch +1).
## - to_relay: the relay's live copy dropped while it lacked channel.follow, a
##   `subscriptions` frame adds it -> the relay's copy shown
##   (follow_handed_over relay +1); Twitcher's later copy dropped.
## - owner_stale / owner_flagged: the relay owns follows, Twitcher's copy
##   first (dropped), the relay's stale or flagged copy -> Twitcher's copy
##   shown (follow_swapped +1).
## - relay_first_stale / relay_first_flagged: the reverse order -> the relay's
##   copy passed on and refused by RSCustom (no alert), Twitcher's later copy
##   shown (follow_rescued twitch +1); exactly one alert, a further relay copy
##   and the same envelope again never alert.
## - owner_live: the relay's live copy shown, Twitcher's dropped.
func _test_relay_follow_handover() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var tw: RSTwitcher = RS.twitcher
	var c: RSCustom = RS.custom
	var saved := _follow_test_setup()
	var got: Array[RSTwitchEventData] = []
	var grab := func(d: RSTwitchEventData) -> void: got.append(d)
	RS.followed.connect(grab)
	var body := _follow_body("2026-12-19T11:59:58Z")
	var bad: Array[String] = []
	# Starts a scenario: fresh window, nothing captured; `ready_types` null
	# leaves the relay reconnected but not ready (Twitcher owns follows).
	var start := func(ready_types: Variant) -> void:
		RS.clear_follow_dedupe()
		if typeof(ready_types) == TYPE_NIL:
			relay._reset_connection_state()
		else:
			_relay_ready(ready_types)
		RS._sync_follow_owner()
		relay._newest_ts = -1.0
		got.clear()
	# Records a failed scenario: `want` follows passed on (Twitcher's copies
	# when `twitch_copies`: no relay id), no relay copy refused.
	var check := func(tag: String, want: int, skipped0: int, twitch_copies: bool, extra: bool) -> void:
		var copies_ok := true
		if twitch_copies:
			for d: RSTwitchEventData in got:
				if not d.relay_event_id.is_empty():
					copies_ok = false
		if not (got.size() == want and c.follow_skipped == skipped0 and copies_ok and extra):
			bad.append("%s(passed=%d want=%d skipped=%d twitch_copies=%s extra=%s)" % [
				tag, got.size(), want, c.follow_skipped - skipped0, copies_ok, extra])

	# --- switch: Twitcher before ready, the relay's copy after ready ---
	start.call(null)
	var skipped0: int = c.follow_skipped
	var rdup0: int = RS.follow_cross_dupes["relay"]
	_eventsub("channel.follow", body)
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	relay._newest_ts = -1.0
	_relay_frame("follow", body, _slots_time(0), "smoke-ho-switch")
	await _physics_frames(2)
	check.call("switch", 1, skipped0, true, RS.follow_cross_dupes["relay"] == rdup0 + 1)

	# --- revoke: the relay's copy first, Twitcher's after the revocation ---
	start.call(SMOKE_ALL_SUB_TYPES)
	skipped0 = c.follow_skipped
	var tdup0: int = RS.follow_cross_dupes["twitch"]
	_relay_frame("follow", body, _slots_time(0), "smoke-ho-revoke")
	_relay_subscriptions(["channel.cheer"])
	_eventsub("channel.follow", body)
	await _physics_frames(2)
	check.call("revoke", 1, skipped0, false, RS.follow_source() == tw and RS.follow_cross_dupes["twitch"] == tdup0 + 1)

	# --- repeats: different follows never pair ---
	var other := {"user_id": "990000077", "user_login": "rso_smoke_follower2", "user_name": "RsoSmokeFollower2",
		"followed_at": "2026-12-19T11:59:59Z"}
	start.call(SMOKE_ALL_SUB_TYPES)
	skipped0 = c.follow_skipped
	_relay_frame("follow", body, _slots_time(0), "smoke-ho-rep-a")
	_relay_frame("follow", other, _slots_time(0), "smoke-ho-rep-b")
	_eventsub("channel.follow", body)
	_eventsub("channel.follow", other)
	await _physics_frames(2)
	check.call("repeats_relay", 2, skipped0, false, true)
	start.call(["channel.cheer"])
	_eventsub("channel.follow", body)
	_eventsub("channel.follow", _follow_body("2026-12-19T12:00:05Z"))
	await _physics_frames(2)
	check.call("repeats_twitch", 2, skipped0, true, true)

	# --- the relay's backlog copy, Twitcher's copy after ready ---
	start.call(null)
	skipped0 = c.follow_skipped
	var rescued0: int = RS.follow_rescued["twitch"]
	_relay_frame("follow", body, _slots_time(-3), "smoke-ho-backlog-after")
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	_eventsub("channel.follow", body)
	await _physics_frames(2)
	check.call("backlog_then_twitch_after_ready", 1, skipped0, true,
		RS.follow_source() == relay and RS.follow_rescued["twitch"] == rescued0 + 1)

	# --- the relay's backlog copy and Twitcher's copy before ready, both orders ---
	for order: String in ["backlog_then_twitch_before_ready", "twitch_then_backlog"]:
		start.call(null)
		skipped0 = c.follow_skipped
		if order == "twitch_then_backlog":
			_eventsub("channel.follow", body)
		_relay_frame("follow", body, _slots_time(-3), "smoke-ho-%s" % order)
		if order == "backlog_then_twitch_before_ready":
			_eventsub("channel.follow", body)
		_relay_ready(SMOKE_ALL_SUB_TYPES)
		await _physics_frames(2)
		check.call(order, 1, skipped0, true, true)

	# --- closed: Twitcher's copy handed over when the relay closes ---
	start.call(SMOKE_ALL_SUB_TYPES)
	skipped0 = c.follow_skipped
	var handed0: int = RS.follow_handed_over["twitch"]
	rdup0 = RS.follow_cross_dupes["relay"]
	_eventsub("channel.follow", body)
	await _physics_frames(2)
	var closed_dropped: bool = got.is_empty()
	relay._on_closed()
	await _physics_frames(2)
	var closed_now: bool = got.size() == 1 and RS.follow_handed_over["twitch"] == handed0 + 1
	relay._reset_connection_state()
	_relay_frame("follow", body, _slots_time(-3), "smoke-ho-closed-replayed")
	await _physics_frames(2)
	check.call("closed", 1, skipped0, true, closed_dropped and closed_now and RS.follow_cross_dupes["relay"] == rdup0 + 1)

	# --- revoked_never_sent ---
	start.call(SMOKE_ALL_SUB_TYPES)
	skipped0 = c.follow_skipped
	handed0 = RS.follow_handed_over["twitch"]
	_eventsub("channel.follow", body)
	await _physics_frames(2)
	var rv_dropped: bool = got.is_empty()
	_relay_subscriptions(["channel.raid"])
	await _physics_frames(2)
	var rv_now: bool = got.size() == 1 and RS.follow_handed_over["twitch"] == handed0 + 1
	_relay_subscriptions(SMOKE_ALL_SUB_TYPES)
	_relay_subscriptions(["channel.raid"])
	await _physics_frames(2)
	var rv_once: bool = got.size() == 1 and RS.follow_handed_over["twitch"] == handed0 + 1
	relay._newest_ts = -1.0
	_relay_frame("follow", body, _slots_time(0), "smoke-ho-revoked-late")
	await _physics_frames(2)
	check.call("revoked_never_sent", 1, skipped0, true, rv_dropped and rv_now and rv_once)

	# --- no_signal: the replayed copy's arrival hands follows over first ---
	start.call(SMOKE_ALL_SUB_TYPES)
	skipped0 = c.follow_skipped
	handed0 = RS.follow_handed_over["twitch"]
	_eventsub("channel.follow", body)
	await _physics_frames(2)
	var ns_dropped: bool = got.is_empty()
	relay._reset_connection_state()
	_relay_frame("follow", body, _slots_time(-3), "smoke-ho-no-signal")
	await _physics_frames(2)
	check.call("no_signal", 1, skipped0, true, ns_dropped and RS.follow_handed_over["twitch"] == handed0 + 1)

	# --- safety_net: handover skipped, the replayed copy rescues Twitcher's ---
	start.call(SMOKE_ALL_SUB_TYPES)
	skipped0 = c.follow_skipped
	rescued0 = RS.follow_rescued["twitch"]
	_eventsub("channel.follow", body)
	await _physics_frames(2)
	var sn_dropped: bool = got.is_empty()
	relay._reset_connection_state()
	RS._follow_owner_seen = "twitch" # pretend the handover already ran
	_relay_frame("follow", body, _slots_time(-3), "smoke-ho-safety-net")
	await _physics_frames(2)
	check.call("safety_net", 1, skipped0, true, sn_dropped and RS.follow_rescued["twitch"] == rescued0 + 1)

	# --- to_relay: the relay's dropped live copy handed over to it ---
	start.call(["channel.raid"])
	skipped0 = c.follow_skipped
	var handed_r0: int = RS.follow_handed_over["relay"]
	tdup0 = RS.follow_cross_dupes["twitch"]
	_relay_frame("follow", body, _slots_time(0), "smoke-ho-to-relay")
	await _physics_frames(2)
	var tr_dropped: bool = got.is_empty()
	_relay_subscriptions(SMOKE_ALL_SUB_TYPES)
	await _physics_frames(2)
	var tr_now: bool = got.size() == 1 and RS.follow_handed_over["relay"] == handed_r0 + 1 \
		and got[0].relay_event_id == "smoke-ho-to-relay"
	_eventsub("channel.follow", body)
	await _physics_frames(2)
	check.call("to_relay", 1, skipped0, false, tr_dropped and tr_now and RS.follow_cross_dupes["twitch"] == tdup0 + 1)

	# --- owner_stale / owner_flagged: the relay owns follows, Twitcher's copy
	# waits (dropped), the relay's copy is stale or flagged backfill -> Twitcher's
	# copy alerted instead, carrying the relay envelope id; the same envelope
	# again, or another relay copy of the follow, never alerts twice ---
	for mode: String in ["owner_stale", "owner_flagged"]:
		start.call(SMOKE_ALL_SUB_TYPES)
		skipped0 = c.follow_skipped
		var alerted0: int = c.follow_alerted
		var swapped0: int = RS.follow_swapped
		var dups0: int = c.follow_duplicates
		rdup0 = RS.follow_cross_dupes["relay"]
		var env_id := "smoke-ho-%s" % mode
		_eventsub("channel.follow", body)
		await _physics_frames(2)
		var ow_dropped: bool = got.is_empty()
		var relay_body := body.duplicate()
		var ts := _slots_time(0)
		if mode == "owner_stale":
			relay._newest_ts = Time.get_unix_time_from_system()
			ts = _slots_time(-int(RSCustom.FOLLOW_MAX_AGE_S) - 60)
		else:
			relay_body["backfill"] = true
		_relay_frame("follow", relay_body, ts, env_id)
		await _physics_frames(2)
		var ow_swapped: bool = got.size() == 1 and RS.follow_swapped == swapped0 + 1 \
			and c.follow_alerted == alerted0 + 1 and got[0].relay_event_id == env_id \
			and not got[0].relay_replay and got[0].relay_ts < 0.0 \
			and got[0].followed_at == body["followed_at"]
		# Another live relay copy of the follow inside the window (new id, so
		# follow_seen can't catch it): pairs with the remembered delivered
		# copy, dropped.
		relay._newest_ts = -1.0
		_relay_frame("follow", body, _slots_time(0), env_id + "-again")
		await _physics_frames(2)
		var ow_paired: bool = got.size() == 1 and RS.follow_cross_dupes["relay"] == rdup0 + 1
		# Window gone: the same envelope live again reaches RSCustom, refused on
		# the carried id (follow_seen), no second alert.
		RS.clear_follow_dedupe()
		_relay_frame("follow", body, _slots_time(0), env_id)
		await _physics_frames(2)
		var ow_seen: bool = c.follow_duplicates == dups0 + 1 and c.follow_alerted == alerted0 + 1
		if not (ow_dropped and ow_swapped and ow_paired and ow_seen and c.follow_skipped == skipped0):
			bad.append("%s(dropped=%s swapped=%s paired=%s seen=%s passed=%d skipped=%d)" % [
				mode, ow_dropped, ow_swapped, ow_paired, ow_seen, got.size(), c.follow_skipped - skipped0])

	# --- relay_first_stale / relay_first_flagged: the reverse order of
	# owner_stale / owner_flagged. The relay owns follows and its stale or
	# flagged copy comes first: passed on, RSCustom refuses it (records its id,
	# no alert); Twitcher's live copy after it pairs with it and is alerted
	# (follow_rescued twitch +1, no relay id), exactly one alert; another relay
	# copy inside the window is dropped, and the same envelope again never
	# alerts ---
	for mode: String in ["relay_first_stale", "relay_first_flagged"]:
		start.call(SMOKE_ALL_SUB_TYPES)
		var rf_skipped0: int = c.follow_skipped
		var rf_alerted0: int = c.follow_alerted
		var rf_dups0: int = c.follow_duplicates
		var rf_rescued0: int = RS.follow_rescued["twitch"]
		var rf_swapped0: int = RS.follow_swapped
		rdup0 = RS.follow_cross_dupes["relay"]
		var rf_id := "smoke-ho-%s" % mode
		var rf_body := body.duplicate()
		var rf_ts := _slots_time(0)
		if mode == "relay_first_stale":
			relay._newest_ts = Time.get_unix_time_from_system()
			rf_ts = _slots_time(-int(RSCustom.FOLLOW_MAX_AGE_S) - 60)
		else:
			rf_body["backfill"] = true
		_relay_frame("follow", rf_body, rf_ts, rf_id)
		await _physics_frames(2)
		var rf_refused: bool = RS.follow_source() == relay and got.size() == 1 \
			and got[0].relay_event_id == rf_id and c.follow_skipped == rf_skipped0 + 1 \
			and c.follow_alerted == rf_alerted0
		_eventsub("channel.follow", body)
		await _physics_frames(2)
		var rf_alerted: bool = got.size() == 2 and got[1].relay_event_id.is_empty() \
			and RS.follow_rescued["twitch"] == rf_rescued0 + 1 and c.follow_alerted == rf_alerted0 + 1 \
			and RS.follow_swapped == rf_swapped0 and got[1].followed_at == body["followed_at"]
		# Another live relay copy inside the window (new id): dropped against
		# Twitcher's remembered copy.
		relay._newest_ts = -1.0
		_relay_frame("follow", body, _slots_time(0), rf_id + "-again")
		await _physics_frames(2)
		var rf_paired: bool = got.size() == 2 and RS.follow_cross_dupes["relay"] == rdup0 + 1
		# Window gone: the same envelope live again is refused on its id.
		RS.clear_follow_dedupe()
		_relay_frame("follow", body, _slots_time(0), rf_id)
		await _physics_frames(2)
		var rf_seen: bool = c.follow_duplicates == rf_dups0 + 1 and c.follow_alerted == rf_alerted0 + 1
		if not (rf_refused and rf_alerted and rf_paired and rf_seen and c.follow_skipped == rf_skipped0 + 1):
			bad.append("%s(refused=%s alerted=%s paired=%s seen=%s passed=%d alerts=%d skipped=%d)" % [
				mode, rf_refused, rf_alerted, rf_paired, rf_seen, got.size(), c.follow_alerted - rf_alerted0,
				c.follow_skipped - rf_skipped0])

	# --- owner_live: as above with a live relay copy -> the relay's copy is
	# passed on (no swap) ---
	start.call(SMOKE_ALL_SUB_TYPES)
	skipped0 = c.follow_skipped
	var swapped_l0: int = RS.follow_swapped
	_eventsub("channel.follow", body)
	_relay_frame("follow", body, _slots_time(0), "smoke-ho-owner-live")
	await _physics_frames(2)
	check.call("owner_live", 1, skipped0, false, RS.follow_swapped == swapped_l0
		and got.size() == 1 and got[0].relay_event_id == "smoke-ho-owner-live" and RS._follow_recent.is_empty())

	RS.followed.disconnect(grab)
	_follow_test_restore(saved)
	_report("relay_follow_handover", bad.is_empty(),
		"switch revoke repeats backlog(after_ready,before_ready,twitch_first) closed revoked_never_sent no_signal safety_net to_relay owner_stale owner_flagged relay_first_stale relay_first_flagged owner_live bad=[%s]" % ",".join(bad))


## Follows keyed by Twitch's followed_at (RSMain.follow_dedupe_key). F1 and F2
## are two follows by the smoke user (unfollow, follow again) with different
## followed_at, so their copies never pair; Twitcher's and the relay's copies
## of one follow carry the same followed_at and do.
## - two_follows: the relay's F1 replayed (backlog, dropped), ready, the relay's
##   live F2 (shown), Twitcher's late F1 (shown: pairs with the backlog copy),
##   Twitcher's F2 (dropped against the relay's) -> passed on F2, F1.
## - same_follow: the relay owns follows, its live F1, then Twitcher's F1 ->
##   shown once, the two copies paired off, nothing left remembered.
## - keys: Twitcher's and the relay's copies give the same key; different
##   followed_at -> different keys; empty, blank or missing followed_at ->
##   follow:<user>; login / name fallback; "" for nobody named or null.
func _test_relay_follow_key() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var c: RSCustom = RS.custom
	var saved := _follow_test_setup()
	var uid := str(SMOKE_USER_ID)
	var f1 := _follow_body("2026-12-19T11:59:50Z")
	var f2 := _follow_body("2026-12-19T11:59:58Z")
	var got: Array[RSTwitchEventData] = []
	var grab := func(d: RSTwitchEventData) -> void: got.append(d)
	RS.followed.connect(grab)
	# followed_at of every follow passed on, in order.
	var passed := func() -> Array:
		var out := []
		for d: RSTwitchEventData in got:
			out.append(d.followed_at)
		return out
	var bad: Array[String] = []

	# --- two_follows ---
	RS.clear_follow_dedupe()
	relay._reset_connection_state()
	RS._sync_follow_owner()
	var skipped0: int = c.follow_skipped
	_relay_frame("follow", f1, _slots_time(-2), "smoke-fk-f1-replayed")
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	relay._newest_ts = -1.0
	_relay_frame("follow", f2, _slots_time(0), "smoke-fk-f2-live")
	_eventsub("channel.follow", f1)
	_eventsub("channel.follow", f2)
	await _physics_frames(2)
	if passed.call() != [f2.followed_at, f1.followed_at] or c.follow_skipped != skipped0:
		bad.append("two_follows(passed=%s skipped=%d)" % [passed.call(), c.follow_skipped - skipped0])

	# --- same_follow ---
	RS.clear_follow_dedupe()
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	relay._newest_ts = -1.0
	got.clear()
	_relay_frame("follow", f1, _slots_time(0), "smoke-fk-same-live")
	_eventsub("channel.follow", f1)
	await _physics_frames(2)
	if passed.call() != [f1.followed_at] or not RS._follow_recent.is_empty():
		bad.append("same_follow(passed=%s left=%d)" % [passed.call(), RS._follow_recent.size()])

	# --- keys ---
	var key_of := func(b: Dictionary) -> String:
		return RSMain.follow_dedupe_key(RSTwitchEventData.create_from_event_body("channel.follow", b))
	var relay_key_of := func(b: Dictionary) -> String:
		return RSMain.follow_dedupe_key(RSTwitchEventData.create_from_event_body("channel.follow",
			RSNivekRelay.follow_event_body(b)))
	var no_at := f1.duplicate()
	no_at.erase("followed_at")
	var key_cases := [
		[f1, "follow:%s:2026-12-19T11:59:50Z" % uid],
		[f2, "follow:%s:2026-12-19T11:59:58Z" % uid],
		[f1.merged({"followed_at": " 2026-12-19T11:59:50Z "}, true), "follow:%s:2026-12-19T11:59:50Z" % uid],
		[f1.merged({"followed_at": ""}, true), "follow:%s" % uid],
		[f1.merged({"followed_at": "   "}, true), "follow:%s" % uid],
		[no_at, "follow:%s" % uid],
		[{"user_login": " RSO_Smoke_X ", "user_name": "X", "followed_at": ""}, "follow:login:rso_smoke_x"],
		[{"user_id": "0", "user_login": "", "user_name": "Follower Y", "followed_at": "t"}, "follow:name:follower y:t"],
	]
	for kc: Array in key_cases:
		var k: String = key_of.call(kc[0])
		var rk: String = relay_key_of.call(kc[0])
		if k != kc[1] or rk != kc[1]:
			bad.append("key(%s=%s/%s)" % [kc[1], k, rk])
	if key_of.call({"followed_at": ""}) != "" or RSMain.follow_dedupe_key(null) != "":
		bad.append("key(nobody)")

	RS.followed.disconnect(grab)
	_follow_test_restore(saved)
	_report("relay_follow_key", bad.is_empty(), "two_follows same_follow keys bad=[%s]" % ",".join(bad))


## The streamer's identity from nivek's ready frame (broadcaster_user_id,
## broadcaster_user_login), after Start, with only a dummy device token
## (Twitcher not running) and no socket:
## - parse: RSNivekRelay.parse_broadcaster_identity keeps a digits id (string
##   or JSON number) and a valid login (lowercased); junk reads "".
## - fill rule: RSMain.fill_blank_broadcaster fills only blanks, the name only
##   with the id or next to the same saved id, never next to a different one.
## - live: a ready frame fills blank broadcaster_id / broadcaster_name in
##   RS.settings and on disk; every other stored setting is unchanged; a later
##   ready frame naming another account changes nothing; a saved id with a
##   blank name gets the name only from the same account.
## - missing / empty / junk fields (older nivek, failed lookup): nothing
##   filled, no identity signal, the relay is still ready.
func _test_relay_identity() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var tw: RSTwitcher = RS.twitcher
	var s: RSSettings = RS.settings
	var saved := _follow_test_setup()
	var saved_id: String = s.broadcaster_id
	var saved_name: String = s.broadcaster_name
	var saved_chat_user: Variant = tw.twitch_chat.broadcaster_user
	var device_only: bool = not tw.is_ready and not tw.is_connected_to_twitch and relay.is_enabled() \
		and relay.broadcaster_identity_received.is_connected(RS.apply_relay_identity)
	var seen: Array = []
	var on_identity := func(i: String, l: String) -> void: seen.append([i, l])
	relay.broadcaster_identity_received.connect(on_identity)

	# --- parse ---
	var p1 := RSNivekRelay.parse_broadcaster_identity({"broadcaster_user_id": "443367221", "broadcaster_user_login": " TimAllen_1 "})
	var p2 := RSNivekRelay.parse_broadcaster_identity({"broadcaster_user_id": 443367221})
	var p3 := RSNivekRelay.parse_broadcaster_identity({"broadcaster_user_id": "abc", "broadcaster_user_login": "has space"})
	var p4 := RSNivekRelay.parse_broadcaster_identity({"broadcaster_user_id": "-5", "broadcaster_user_login": ""})
	var p5 := RSNivekRelay.parse_broadcaster_identity({"broadcaster_user_id": null, "broadcaster_user_login": {"a": 1}})
	var parse_ok: bool = p1 == {"id": "443367221", "login": "timallen_1"} and p2 == {"id": "443367221", "login": ""} \
		and p3 == {"id": "", "login": ""} and p4 == {"id": "", "login": ""} and p5 == {"id": "", "login": ""}

	# --- fill rule on a throwaway RSSettings ---
	var t := RSSettings.new()
	var f1 := RSMain.fill_blank_broadcaster(t, "111", "first")
	var blank_ok: bool = f1 == PackedStringArray(["broadcaster_id", "broadcaster_name"]) \
		and t.broadcaster_id == "111" and t.broadcaster_name == "first"
	var f2 := RSMain.fill_blank_broadcaster(t, "222", "second")
	var keep_ok: bool = f2.is_empty() and t.broadcaster_id == "111" and t.broadcaster_name == "first"
	t.broadcaster_name = ""
	var f3 := RSMain.fill_blank_broadcaster(t, "222", "second")
	var other_ok: bool = f3.is_empty() and t.broadcaster_name == ""
	var f4 := RSMain.fill_blank_broadcaster(t, "111", "FIRST")
	var same_ok: bool = f4 == PackedStringArray(["broadcaster_name"]) and t.broadcaster_name == "first"
	var t2 := RSSettings.new()
	var f5 := RSMain.fill_blank_broadcaster(t2, "not-digits", "x")
	var f6 := RSMain.fill_blank_broadcaster(t2, "333", "")
	var partial_ok: bool = f5.is_empty() and t2.broadcaster_id == "333" and t2.broadcaster_name == "" \
		and f6 == PackedStringArray(["broadcaster_id"])
	var rule_ok: bool = blank_ok and keep_ok and other_ok and same_ok and partial_ok

	# --- live: blank settings filled from ready, saved to disk, rest unchanged ---
	var path := RSSettings.get_settings_filepath()
	s.broadcaster_id = ""
	s.broadcaster_name = ""
	RS.save_settings()
	var disk0 := _settings_storage_snapshot(_reload_settings(path))
	var filled0: int = RS.relay_identity_filled
	relay._reset_connection_state()
	relay._on_message(JSON.stringify({"type": "ready", "broadcaster_user_id": "443367221",
		"broadcaster_user_login": "timallenfanclubofficial",
		"enabled_subscription_types": ["channel.cheer", "channel.raid"]}).to_utf8_buffer())
	var disk1 := _settings_storage_snapshot(_reload_settings(path))
	var diff1 := _settings_snapshot_differs(disk0, disk1)
	diff1.sort()
	var live_ok: bool = relay.is_ready() and s.broadcaster_id == "443367221" \
		and s.broadcaster_name == "timallenfanclubofficial" and RS.relay_identity_filled == filled0 + 1 \
		and diff1 == PackedStringArray(["broadcaster_id", "broadcaster_name"]) \
		and relay.broadcaster_user_login == "timallenfanclubofficial"
	# Another account later: nothing changes, nothing saved.
	relay._reset_connection_state()
	relay._on_message(JSON.stringify({"type": "ready", "broadcaster_user_id": "999",
		"broadcaster_user_login": "someone_else"}).to_utf8_buffer())
	var disk2 := _settings_storage_snapshot(_reload_settings(path))
	var no_overwrite: bool = s.broadcaster_id == "443367221" and s.broadcaster_name == "timallenfanclubofficial" \
		and RS.relay_identity_filled == filled0 + 1 and _settings_snapshot_differs(disk1, disk2).is_empty()
	# Saved id, blank name: only the same account fills the name.
	s.broadcaster_name = ""
	relay._reset_connection_state()
	relay._on_message(JSON.stringify({"type": "ready", "broadcaster_user_id": "999",
		"broadcaster_user_login": "someone_else"}).to_utf8_buffer())
	var name_kept_blank: bool = s.broadcaster_name == "" and s.broadcaster_id == "443367221"
	relay._reset_connection_state()
	relay._on_message(JSON.stringify({"type": "ready", "broadcaster_user_id": "443367221",
		"broadcaster_user_login": "timallenfanclubofficial"}).to_utf8_buffer())
	var name_filled: bool = s.broadcaster_name == "timallenfanclubofficial" and RS.relay_identity_filled == filled0 + 2

	# --- missing / empty / junk: nothing filled, still connected ---
	s.broadcaster_id = ""
	s.broadcaster_name = ""
	seen.clear()
	var filled1: int = RS.relay_identity_filled
	var graceful := true
	for frame: Dictionary in [{"type": "ready"}, {"type": "ready", "broadcaster_user_id": "", "broadcaster_user_login": ""},
			{"type": "ready", "broadcaster_user_id": null}, {"type": "ready", "broadcaster_user_id": "x1", "broadcaster_user_login": "a b"},
			{"type": "ready", "broadcaster_user_id": [1], "broadcaster_user_login": 5}]:
		relay._reset_connection_state()
		relay._on_message(JSON.stringify(frame).to_utf8_buffer())
		graceful = graceful and relay.is_ready()
	var missing_ok: bool = graceful and seen.is_empty() and RS.relay_identity_filled == filled1 \
		and s.broadcaster_id == "" and s.broadcaster_name == ""
	# Login only (id lookup failed): passed on, but nothing filled without an id.
	relay._reset_connection_state()
	relay._on_message(JSON.stringify({"type": "ready", "broadcaster_user_login": "only_login"}).to_utf8_buffer())
	var login_only: bool = seen.size() == 1 and s.broadcaster_id == "" and s.broadcaster_name == "" \
		and RS.relay_identity_filled == filled1

	relay.broadcaster_identity_received.disconnect(on_identity)
	s.broadcaster_id = saved_id
	s.broadcaster_name = saved_name
	RS.save_settings()
	tw.twitch_chat.broadcaster_user = saved_chat_user
	if not saved_id.is_empty():
		tw.apply_broadcaster_id(saved_id)
	relay.broadcaster_user_id = ""
	relay.broadcaster_user_login = ""
	_follow_test_restore(saved)
	var ok: bool = device_only and parse_ok and rule_ok and live_ok and no_overwrite and name_kept_blank \
		and name_filled and missing_ok and login_only
	_report("relay_identity", ok,
		"device_token_only=%s parse=%s fill_rule=%s(blank=%s keep=%s other_account=%s same_account=%s partial=%s) live_fill=%s(diff=[%s]) no_overwrite=%s name_other_account_blank=%s name_same_account=%s missing_graceful=%s login_only=%s" % [
		device_only, parse_ok, rule_ok, blank_ok, keep_ok, other_ok, same_ok, partial_ok, live_ok, ",".join(diff1),
		no_overwrite, name_kept_blank, name_filled, missing_ok, login_only])


## Smoke user's bits counted in RSSummaryMng (0 before any).
func _summary_bits() -> int:
	var summary: RSSummaryMng.RSSummary = RS.summary_mng.summary
	if summary == null or not summary.user_interactions.has(SMOKE_USER_ID):
		return 0
	var inter: RSUser.Interactions = summary.user_interactions[SMOKE_USER_ID]
	return inter.bits_count


## All seven Twitch event kinds through the nivek relay, and RSMain's sub /
## raid router (sub_raid_source, _route_sub_raid), after Start with a dummy
## device token and relay url (no socket, Twitcher not running); alerts and
## names off unless stated. Captures RS.subscribed / sub_gifted /
## resubscribed / raided and counts RSCustom.sub_alerted / raid_alerted.
## a) seven_kinds: with every type confirmed in the ready frame, a cheer, a
##    channel-point redemption, a follow, a subscribe, a sub_gift, a resub and
##    a raid in nivek's exact payload shapes are each delivered once from the
##    relay (cheer and redemption counted in the summary, follow, sub and raid
##    alerted, sub and raid counted); field parity with the Twitch bodies.
## b) both_sources: the same sub, raid, gift batch, resub (either order),
##    cheer, redemption and follow from both sources -> shown / counted once.
## c) repeats: two gifted subs to one viewer and one raider twice (same
##    content, distinct envelope ids), alone (rr) and with Twitcher's copies
##    interleaved, before and after (rtrt, ttrr, rrtt) -> each shown; the same envelope re-sent -> dropped
##    (sub_raid_id_dupes); Twitcher alone (relay off) shows its repeats too.
## d) transition: Twitcher's copy before ready, the relay's replayed copy ->
##    once; revoke channel.subscribe mid-stream -> Twitcher's later copy
##    dropped; Twitcher's copy dropped while the relay owned subs, the relay
##    closes -> handed over once, the replay after reconnect dropped; a stale
##    relay copy with Twitcher's copy waiting -> Twitcher's shown; a stale or
##    replayed relay copy alone -> not shown (sub_raid_refused).
## e) gift_resub_no_alert: with alerts on, a relay sub_gift and resub spawn no
##    alert layer, a subscribe spawns one (the visible behaviour of the
##    Twitcher path).
## f) malformed: nameless or non-object payloads dropped (sub_raid_invalid),
##    an anonymous gift kept, string numbers read; the cursor advances.
func _test_relay_sub_raid() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var tw: RSTwitcher = RS.twitcher
	var c: RSCustom = RS.custom
	var saved := _follow_test_setup()
	RS.clear_sub_raid_dedupe()
	var wired: bool = _sub_raid_router_wired()
	var subs: Array[RSTwitchEventData] = []
	var gifts: Array[RSTwitchEventData] = []
	var resubs: Array[RSTwitchEventData] = []
	var raids: Array[RSTwitchEventData] = []
	var cheers: Array[RSTwitchEventData] = []
	var redeems: Array[RSTwitchEventData] = []
	var g_sub := func(d: RSTwitchEventData) -> void: subs.append(d)
	var g_gift := func(d: RSTwitchEventData) -> void: gifts.append(d)
	var g_resub := func(d: RSTwitchEventData) -> void: resubs.append(d)
	var g_raid := func(d: RSTwitchEventData) -> void: raids.append(d)
	var g_cheer := func(d: RSTwitchEventData) -> void: cheers.append(d)
	var g_redeem := func(d: RSTwitchEventData) -> void: redeems.append(d)
	RS.subscribed.connect(g_sub)
	RS.sub_gifted.connect(g_gift)
	RS.resubscribed.connect(g_resub)
	RS.raided.connect(g_raid)
	relay.cheered.connect(g_cheer)
	relay.channel_points_redeemed.connect(g_redeem)
	var clear_all := func() -> void:
		subs.clear()
		gifts.clear()
		resubs.clear()
		raids.clear()
		cheers.clear()
		redeems.clear()
		RS.clear_sub_raid_dedupe()
		RS.clear_follow_dedupe()
		relay._newest_ts = -1.0
	var uid := str(SMOKE_USER_ID)
	var who := {"user_id": uid, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	var sub_p: Dictionary = who.merged({"tier": "1000", "is_gift": false})
	var gifted_p: Dictionary = who.merged({"tier": "1000", "is_gift": true})
	var gift_p := {"user_id": "990000055", "user_login": "rso_smoke_gifter", "user_name": "RsoSmokeGifter",
		"is_anonymous": false, "tier": "2000", "total": 5, "cumulative_total": 12}
	var resub_p: Dictionary = who.merged({"tier": "1000", "message": "two years!", "cumulative_months": 24,
		"duration_months": 1})
	var raid_p := {"from_broadcaster_user_id": uid, "from_broadcaster_user_login": SMOKE_USER,
		"from_broadcaster_user_name": "RsoSmokeUser", "viewers": 42}
	var now_t := _slots_time(0)
	var bad: Array[String] = []

	# --- a) all seven kinds, relay only ---
	_relay_ready(SMOKE_ALL_SUB_TYPES)
	clear_all.call()
	var sources_ok: bool = not tw.is_ready and RS.cheer_source() == relay and RS.redemption_source() == relay \
		and RS.follow_source() == relay
	for kind: String in RSNivekRelay.SUB_RAID_SUBSCRIPTIONS:
		sources_ok = sources_ok and RS.sub_raid_source(kind) == relay
	RS.rebind_cheer_source()
	RS.rebind_redemption_source()
	var counts0: Array = _sub_raid_counts()
	var bits0: int = _summary_bits()
	const SR_TITLE := "rso smoke sub raid probe"
	var redeem0: Array = _redeem_counts(SR_TITLE)
	var fa0: int = c.follow_alerted
	var sa0: int = c.sub_alerted
	var ra0: int = c.raid_alerted
	_relay_frame("cheer", who.merged({"is_anonymous": false, "bits": 100, "message": "smoke"}), now_t, "smoke-sr-cheer")
	_relay_frame("redemption", who.merged({"reward_id": "r1", "reward_title": SR_TITLE, "reward_cost": 5,
		"user_input": "", "status": "unfulfilled", "redemption_id": "rid-1"}), now_t, "smoke-sr-redeem")
	_relay_frame("follow", _follow_body("2026-12-20T10:00:00Z"), now_t, "smoke-sr-follow")
	_relay_frame("subscribe", sub_p, now_t, "smoke-sr-sub")
	_relay_frame("sub_gift", gift_p, now_t, "smoke-sr-gift")
	_relay_frame("resub", resub_p, now_t, "smoke-sr-resub")
	var seq_a := _relay_frame("raid", raid_p, now_t, "smoke-sr-raid")
	await _physics_frames(2)
	var parity_bad: Array[String] = []
	if subs.size() == 1:
		var ref := RSTwitchEventData.create_from_event_body("channel.subscribe", sub_p)
		for f: String in ["type", "user_id", "username", "display_name", "tier", "is_gift"]:
			if subs[0].get(f) != ref.get(f):
				parity_bad.append("sub.%s" % f)
	if raids.size() == 1:
		var ref := RSTwitchEventData.create_from_event_body("channel.raid", raid_p)
		for f: String in ["type", "from_broadcaster_user_id", "from_broadcaster_username", "from_broadcaster_display_name", "viewers"]:
			if raids[0].get(f) != ref.get(f):
				parity_bad.append("raid.%s" % f)
	if resubs.size() == 1:
		var ref := RSTwitchEventData.create_from_event_body("channel.subscription.message",
			resub_p.merged({"message": {"text": "two years!", "emotes": []}}, true))
		for f: String in ["type", "user_id", "username", "tier", "message", "cumulative_months", "streak_months", "duration_months"]:
			if resubs[0].get(f) != ref.get(f):
				parity_bad.append("resub.%s" % f)
	var gift_fields: bool = gifts.size() == 1 and gifts[0].type == "channel.subscription.gift" and gifts[0].total == 5 \
		and gifts[0].tier == 2000 and gifts[0].cumulative_total == 12 and not gifts[0].is_anonymous \
		and gifts[0].username == "rso_smoke_gifter" and gifts[0].relay_event_id == "smoke-sr-gift"
	var seven_ok: bool = sources_ok and cheers.size() == 1 and redeems.size() == 1 and subs.size() == 1 \
		and gifts.size() == 1 and resubs.size() == 1 and raids.size() == 1 and parity_bad.is_empty() and gift_fields \
		and c.follow_alerted == fa0 + 1 and c.sub_alerted == sa0 + 1 and c.raid_alerted == ra0 + 1 \
		and _sub_raid_counts() == [counts0[0] + 1, counts0[1] + 1] and _summary_bits() == bits0 + 100 \
		and _redeem_counts(SR_TITLE)[0] == redeem0[0] + 1 and relay._last_seq == seq_a

	# --- b) both sources produce the same events: once each ---
	var both := func(tag: String, relay_first: bool) -> void:
		clear_all.call()
		var sa: int = c.sub_alerted
		var ra: int = c.raid_alerted
		var send_relay := func() -> void:
			_relay_frame("subscribe", sub_p, _slots_time(0), "smoke-sr-%s-sub" % tag)
			_relay_frame("raid", raid_p, _slots_time(0), "smoke-sr-%s-raid" % tag)
			_relay_frame("sub_gift", gift_p, _slots_time(0), "smoke-sr-%s-gift" % tag)
			_relay_frame("resub", resub_p, _slots_time(0), "smoke-sr-%s-resub" % tag)
		var send_twitch := func() -> void:
			_eventsub("channel.subscribe", sub_p)
			_eventsub("channel.raid", raid_p)
			_eventsub("channel.subscription.gift", gift_p)
			_eventsub("channel.subscription.message", resub_p.merged({"message": {"text": "two years!", "emotes": []}}, true))
		if relay_first:
			send_relay.call()
			send_twitch.call()
		else:
			send_twitch.call()
			send_relay.call()
		if subs.size() != 1 or raids.size() != 1 or gifts.size() != 1 or resubs.size() != 1 \
				or c.sub_alerted != sa + 1 or c.raid_alerted != ra + 1:
			bad.append("%s(sub=%d raid=%d gift=%d resub=%d)" % [tag, subs.size(), raids.size(), gifts.size(), resubs.size()])
	both.call("relay-first", true)
	both.call("twitch-first", false)
	clear_all.call()
	var bits_b0: int = _summary_bits()
	var redeem_b0: Array = _redeem_counts(SR_TITLE)
	_relay_frame("cheer", who.merged({"is_anonymous": false, "bits": 50, "message": "both"}), now_t, "smoke-sr-both-cheer")
	_eventsub("channel.cheer", who.merged({"is_anonymous": false, "bits": 50, "message": "both"}))
	_relay_frame("redemption", who.merged({"reward_id": "r1", "reward_title": SR_TITLE, "reward_cost": 5,
		"user_input": "", "status": "unfulfilled"}), now_t, "smoke-sr-both-redeem")
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body(SR_TITLE))
	await _physics_frames(2)
	var paid_once: bool = _summary_bits() == bits_b0 + 50 and _redeem_counts(SR_TITLE)[0] == redeem_b0[0] + 1
	var follow_once := await _follow_send_both("sr-both-follow", "relay")
	var both_ok: bool = bad.is_empty() and paid_once and follow_once.is_empty()
	if not follow_once.is_empty():
		bad.append(follow_once)

	# --- c) repeated real events with the same content ---
	var repeats := func(tag: String, order: String) -> void:
		clear_all.call()
		var sa: int = c.sub_alerted
		var ra: int = c.raid_alerted
		var r := func(k: int) -> void:
			_relay_frame("subscribe", gifted_p, _slots_time(0), "smoke-sr-%s-gift%d" % [tag, k])
			_relay_frame("raid", raid_p, _slots_time(0), "smoke-sr-%s-raid%d" % [tag, k])
		var t := func() -> void:
			_eventsub("channel.subscribe", gifted_p)
			_eventsub("channel.raid", raid_p)
		# Each letter of `order`: r = the relay's next copy, t = Twitcher's.
		var n := 0
		for step: String in order:
			if step == "r":
				n += 1
				r.call(n)
			elif step == "t":
				t.call()
		if subs.size() != 2 or raids.size() != 2 or c.sub_alerted != sa + 2 or c.raid_alerted != ra + 2:
			bad.append("repeat-%s(sub=%d raid=%d)" % [order, subs.size(), raids.size()])
	for order: String in ["rr", "rtrt", "ttrr", "rrtt"]:
		repeats.call("rep-%s" % order, order)
	# Two identical gift batches (two envelopes) both pass; the same envelope
	# re-sent does not.
	clear_all.call()
	var iddup0: int = RS.sub_raid_id_dupes
	_relay_frame("sub_gift", gift_p, now_t, "smoke-sr-batch-1")
	_relay_frame("sub_gift", gift_p, now_t, "smoke-sr-batch-2")
	_relay_frame("sub_gift", gift_p, now_t, "smoke-sr-batch-2")
	_relay_frame("subscribe", gifted_p, now_t, "smoke-sr-resent")
	_relay_frame("subscribe", gifted_p, now_t, "smoke-sr-resent")
	var resend_ok: bool = gifts.size() == 2 and subs.size() == 1 and RS.sub_raid_id_dupes == iddup0 + 2
	var repeats_ok: bool = bad.is_empty() and resend_ok

	# --- d) ownership transitions ---
	var t_bad: Array[String] = []
	# Before ready Twitcher owns subs; the relay's replayed copy pairs with it.
	clear_all.call()
	relay._reset_connection_state()
	var tw_owner: bool = RS.sub_raid_source("subscribe") == tw
	_eventsub("channel.subscribe", sub_p)
	_relay_frame("subscribe", sub_p, now_t, "smoke-sr-backlog")
	relay._on_message(JSON.stringify({"type": "ready", "enabled_subscription_types": SMOKE_ALL_SUB_TYPES}).to_utf8_buffer())
	if not tw_owner or subs.size() != 1 or RS.sub_raid_source("subscribe") != relay:
		t_bad.append("before_ready(%d)" % subs.size())
	# Revoke channel.subscribe after the relay's copy: Twitcher's copy dropped.
	clear_all.call()
	_relay_frame("subscribe", sub_p, _slots_time(0), "smoke-sr-revoke")
	var revoked: Array = SMOKE_ALL_SUB_TYPES.duplicate()
	revoked.erase("channel.subscribe")
	_relay_subscriptions(revoked)
	_eventsub("channel.subscribe", sub_p)
	if subs.size() != 1 or RS.sub_raid_source("subscribe") != tw:
		t_bad.append("revoke(%d)" % subs.size())
	_relay_subscriptions(SMOKE_ALL_SUB_TYPES)
	# Twitcher's copy dropped while the relay owned raids; the relay closes.
	clear_all.call()
	var ho0: int = RS.sub_raid_handed_over["twitch"]
	_eventsub("channel.raid", raid_p)
	var dropped_first: bool = raids.is_empty()
	relay._on_closed()
	var handed: bool = raids.size() == 1 and RS.sub_raid_handed_over["twitch"] == ho0 + 1
	relay._reset_connection_state()
	_relay_frame("raid", raid_p, now_t, "smoke-sr-closed-replay")
	relay._on_message(JSON.stringify({"type": "ready", "enabled_subscription_types": SMOKE_ALL_SUB_TYPES}).to_utf8_buffer())
	if not (dropped_first and handed and raids.size() == 1):
		t_bad.append("closed(first_dropped=%s handed=%s raids=%d)" % [dropped_first, handed, raids.size()])
	# A stale relay copy as owner, Twitcher's copy waiting: Twitcher's shown.
	clear_all.call()
	_eventsub("channel.subscribe", sub_p)
	relay._newest_ts = Time.get_unix_time_from_system()
	_relay_frame("subscribe", sub_p, _slots_time(-600), "smoke-sr-stale-paired")
	if subs.size() != 1 or subs[0].relay_event_id != "":
		t_bad.append("stale_paired(%d)" % subs.size())
	# A stale or flagged relay copy alone (no Twitcher): not shown.
	clear_all.call()
	var refused0: int = RS.sub_raid_refused
	relay._newest_ts = Time.get_unix_time_from_system()
	_relay_frame("raid", raid_p, _slots_time(-600), "smoke-sr-stale-alone")
	_relay_frame("subscribe", sub_p.merged({"replay": true}), _slots_time(0), "smoke-sr-flagged-alone")
	if not subs.is_empty() or not raids.is_empty() or RS.sub_raid_refused != refused0 + 2:
		t_bad.append("stale_alone(sub=%d raid=%d)" % [subs.size(), raids.size()])
	var transition_ok: bool = t_bad.is_empty()

	# --- e) gift batch and resub: no new alert; subscribe: one ---
	clear_all.call()
	for n in _event_alerts():
		n.queue_free()
	await get_tree().process_frame
	RS.settings.event_alerts_enabled = true
	var layers0: int = _event_alerts().size()
	_relay_frame("sub_gift", gift_p, _slots_time(0), "smoke-sr-alert-gift")
	_relay_frame("resub", resub_p, _slots_time(0), "smoke-sr-alert-resub")
	await _physics_frames(3)
	var no_new_alert: bool = _event_alerts().size() == layers0 and gifts.size() == 1 and resubs.size() == 1
	_relay_frame("subscribe", sub_p, _slots_time(0), "smoke-sr-alert-sub")
	var sub_alert: bool = await _until(func(): return _event_alerts().size() == layers0 + 1, 1.0)
	RS.settings.event_alerts_enabled = false
	for n in _event_alerts():
		n.queue_free()
	var gift_resub_ok: bool = no_new_alert and sub_alert

	# --- f) malformed payloads ---
	clear_all.call()
	var inv0: int = relay.sub_raid_invalid
	var last_f := 0
	for pair: Array in [["subscribe", "text"], ["subscribe", {"tier": "1000"}], ["resub", [1]],
			["raid", {"viewers": 3}], ["sub_gift", {"is_anonymous": false, "total": 1}]]:
		_seq += 1
		last_f = _seq
		relay._on_message(JSON.stringify({"type": "event", "event": {"seq": _seq, "kind": pair[0], "data": pair[1], "ts": now_t}}).to_utf8_buffer())
	var invalid_ok: bool = relay.sub_raid_invalid == inv0 + 5 and subs.is_empty() and raids.is_empty() \
		and resubs.is_empty() and gifts.is_empty() and relay._last_seq == last_f
	_relay_frame("sub_gift", {"is_anonymous": true, "tier": 1000, "total": "3"}, now_t, "smoke-sr-anon")
	_relay_frame("raid", {"from_broadcaster_user_login": "rso_smoke_raider", "viewers": "12"}, now_t, "smoke-sr-typed")
	var typed_ok: bool = gifts.size() == 1 and gifts[0].is_anonymous and gifts[0].total == 3 and gifts[0].tier == 1000 \
		and raids.size() == 1 and raids[0].viewers == 12 and raids[0].from_broadcaster_user_id == 0
	var malformed_ok: bool = invalid_ok and typed_ok

	# --- Twitcher alone (relay off): its repeats each show ---
	clear_all.call()
	var s: RSSettings = RS.settings
	s.nivek_device_token = saved["token"]
	s.nivek_relay_url = saved["url"]
	RS._sync_sub_raid_owners()
	_eventsub("channel.subscribe", gifted_p)
	_eventsub("channel.subscribe", gifted_p)
	var twitch_alone: bool = RS.sub_raid_source("subscribe") == tw and subs.size() == 2

	RS.subscribed.disconnect(g_sub)
	RS.sub_gifted.disconnect(g_gift)
	RS.resubscribed.disconnect(g_resub)
	RS.raided.disconnect(g_raid)
	relay.cheered.disconnect(g_cheer)
	relay.channel_points_redeemed.disconnect(g_redeem)
	_follow_test_restore(saved)
	RS.rebind_cheer_source()
	RS.rebind_redemption_source()
	var ok: bool = wired and seven_ok and both_ok and repeats_ok and transition_ok and gift_resub_ok \
		and malformed_ok and twitch_alone
	_report("relay_sub_raid", ok,
		"router_wired=%s seven_kinds=%s(sources=%s parity=[%s] gift=%s) both_sources_once=%s(paid_once=%s) repeats=%s(resend=%s) transition=%s(%s) gift_resub_no_alert=%s(no_new=%s sub_alert=%s) malformed=%s(invalid=%s typed=%s) twitch_alone_repeats=%s bad=[%s]" % [
		wired, seven_ok, sources_ok, ",".join(parity_bad), gift_fields, both_ok, paid_once, repeats_ok, resend_ok,
		transition_ok, ",".join(t_bad), gift_resub_ok, no_new_alert, sub_alert, malformed_ok, invalid_ok, typed_ok,
		twitch_alone, ",".join(bad)])


## [subscriptions, raids in] for the smoke user in RSSummaryMng ([0, 0] before any).
func _sub_raid_counts() -> Array:
	var summary: RSSummaryMng.RSSummary = RS.summary_mng.summary
	if summary == null or not summary.user_interactions.has(SMOKE_USER_ID):
		return [0, 0]
	var inter: RSUser.Interactions = summary.user_interactions[SMOKE_USER_ID]
	return [inter.subscriptions_count, inter.raids_in_count]


## [redeem count, channel points spent] for `title` in the smoke user's
## RSSummaryMng interactions ([0, 0] before any).
func _redeem_counts(title: String) -> Array:
	var summary: RSSummaryMng.RSSummary = RS.summary_mng.summary
	if summary == null or not summary.user_interactions.has(SMOKE_USER_ID):
		return [0, 0]
	var inter: RSUser.Interactions = summary.user_interactions[SMOKE_USER_ID]
	return [int(inter.redeems.get(title, 0)), inter.channel_points_spent_count]


## settings.tres as it is on disk now (bypasses the resource cache).
func _reload_settings(path: String) -> RSSettings:
	return ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings


## Every stored RSSettings field except the Twitch app credentials, as
## key -> var_to_str(value) (compared, never printed).
func _settings_storage_snapshot(st: RSSettings) -> Dictionary:
	var out: Dictionary = {}
	if st == null:
		return out
	var script: Script = RSSettings
	for p: Dictionary in script.get_script_property_list():
		if (int(p.usage) & PROPERTY_USAGE_STORAGE) == 0:
			continue
		var key: String = p.name
		if key == "client_id" or key == "client_secret":
			continue
		out[key] = var_to_str(st.get(key))
	return out


## Keys whose snapshot value differs (or that are missing on one side).
func _settings_snapshot_differs(a: Dictionary, b: Dictionary) -> PackedStringArray:
	var out := PackedStringArray()
	if b.is_empty():
		out.append("<settings.tres did not load as RSSettings>")
		return out
	for key: String in a:
		if not b.has(key) or b[key] != a[key]:
			out.append(key)
	for key: String in b:
		if not a.has(key):
			out.append(key)
	return out


## Rects of the config window's Controls outside the tab pages (panel, scroll,
## margin, outer box, TabContainer, footer separator, primary button) plus the
## shown page's rect: what a tab switch or a drawer must never move.
func _tabs_outside_rects(wc: RSWinConfig) -> Dictionary:
	var out := {"window": Rect2(Vector2.ZERO, Vector2(wc.size))}
	var vb := wc.tabs.get_parent() as Control
	var nodes: Array[Control] = [wc.get_node(^"pnl_config") as Control, wc.scr_config, vb.get_parent() as Control, vb]
	for c: Node in vb.get_children():
		if c is Control:
			nodes.append(c as Control)
	for c: Control in nodes:
		out[str(wc.get_path_to(c))] = Rect2(c.global_position, c.size)
	var page := wc.tabs.get_current_tab_control()
	if page != null:
		out["current_page"] = Rect2(page.global_position, page.size)
	return out


## The tabbed config window, on the shown window before Start (first launch):
## - exactly five tabs, titled RSWinConfig.TAB_TITLES ("Start", "Widgets &
##   Banners", "Media & Chat", "Interactions", "Advanced"), Start selected at
##   launch, every title uncut (clip_tabs off, the tab bar fits the window);
## - every control on its tab (Twitch credentials drawer with the channel,
##   Connect, device token, chat / names / alerts toggles and Effects volume on
##   Start; slots, roulette, thanks banner rows and goal bar / unlock rows on
##   Widgets & Banners; Discord invite and the custom media drawer on Media &
##   Chat; the Turn Stream Off Power-up with its note and Kevin channel extras
##   on Interactions; the OBS WebSocket drawer and Toggle Debug View on
##   Advanced); the primary button is outside the tabs;
## - the window height is natural_height: CONFIG_WINDOW_HEIGHT or the tallest
##   tab with every drawer collapsed, at most CONFIG_WINDOW_MAX_HEIGHT (about
##   half the old ~1094 px single page);
## - showing each tab in turn (as a click does): the page shows with no
##   vertical scrollbar and its rows fit (no tab scrolls with its drawers
##   collapsed), the primary button is visible, and nothing outside the pages
##   moves; opening and closing the Start tab's credentials drawer, the Media &
##   Chat tab's custom media drawer and the Advanced tab's OBS drawer moves
##   nothing outside the page either; the window size and natural_height never
##   change and no shown resize is recorded (config_shown_once covers the
##   whole run too);
## - one setting per tab changed through its own control (names on screen,
##   slot machine widget, Discord invite, Turn Stream Off Power-up, OBS host)
##   is in RS.settings and in settings.tres re-read from disk with every other
##   stored setting unchanged; the Power-up toggled on before Start opens no
##   OBS connection; all restored afterwards (settings.tres back as it was);
## - a keyboard change of the Effects volume starts the 0.35 s preview timer;
##   hiding the window cancels it and no preview plays after the settle time.
func _test_config_tabs() -> void:
	_begin()
	const NAME := "config_tabs"
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	await _physics_frames(2)
	var bad: PackedStringArray = []
	var shown: bool = wc.visible and not RS.overlay_active
	var tabs: TabContainer = wc.tabs
	var titles: PackedStringArray = []
	for i: int in tabs.get_tab_count():
		titles.append(tabs.get_tab_title(i))
	var want_titles := PackedStringArray(RSWinConfig.TAB_TITLES)
	var titles_ok: bool = tabs.get_tab_count() == 5 and titles == want_titles \
		and want_titles == PackedStringArray(["Start", "Widgets & Banners", "Media & Chat", "Interactions", "Advanced"])
	if not titles_ok:
		bad.append("titles %s" % [titles])
	if wc.current_tab_index() != RSWinConfig.TAB_START:
		bad.append("tab at launch %d, not Start" % wc.current_tab_index())
	var bar_ok: bool = not tabs.clip_tabs and tabs.use_hidden_tabs_for_min_size \
		and wc.content_min_width() <= wc.scroll_viewport_width() and not wc.scr_config.get_h_scroll_bar().visible
	if not bar_ok:
		bad.append("tab bar doesn't fit: clip_tabs=%s min_w %.1f view_w %.1f" % [tabs.clip_tabs, wc.content_min_width(), wc.scroll_viewport_width()])

	# --- every control on its tab ---
	var btn_debug: Node = wc.vb_advanced.get_node_or_null(^"btn_debug")
	var expect := {
		RSWinConfig.TAB_START: [wc.btn_twitch_credentials_drawer, wc.gc_twitch_credentials, wc.ln_twitch_client_id,
			wc.ln_twitch_client_secret, wc.ln_twitch_redirect_url, wc.lb_twitch_login, wc.btn_connect_twitch,
			wc.ln_device_token, wc.ck_chat_notifications, wc.ck_names_on_screen, wc.ck_event_alerts, wc.sl_effects_volume],
		RSWinConfig.TAB_WIDGETS: [wc.ck_slots_widget, wc.ck_slots_sound, wc.sl_slots_volume,
			wc.lb_slots_volume_value, wc.ck_roulette_widget, wc.ck_thanks, wc.ck_thanks_slots,
			wc.ck_thanks_redemptions, wc.opt_thanks_position,
			wc.btn_thanks_preview, wc.sp_thanks_duration, wc.sp_thanks_min_bits, wc.ck_goal_bar, wc.opt_goal_bar_position,
			wc.ck_goal_unlock_effects, wc.ck_goal_unlock_thanks],
		RSWinConfig.TAB_MEDIA: [wc.ln_discord_url, wc.btn_custom_media_drawer, wc.vb_custom_media, wc.ck_custom_media_agree],
		RSWinConfig.TAB_INTERACTIONS: [wc.lb_interactions_power_ups, wc.ck_turn_stream_off_power_up, wc.lb_turn_stream_off_note,
			wc.ck_mullion_beanz_power_up, wc.ck_jumpscare, wc.lb_interactions_effects, wc.ck_beans_effect, wc.ck_grenades_effect,
			wc.ck_fart_effect, wc.ck_cheer_effect, wc.lb_interactions_channel_extras, wc.ck_kevin_channel_extras],
		RSWinConfig.TAB_ADVANCED: [wc.btn_obs_drawer, wc.gc_obs, wc.ln_obs_host, wc.ln_obs_port, wc.ln_obs_password,
			wc.btn_obs_names_drawer, wc.gc_obs_names, wc.obs_name_edits.get(&"obs_overlay_scene"), btn_debug,
			wc.lb_diagnostics_header, wc.ck_share_diagnostics, wc.lb_diagnostics_note, wc.btn_send_diagnostics,
			wc.lb_diagnostics_status],
	}
	var placed_ok := true
	for t: int in expect:
		for n: Variant in expect[t]:
			if n == null or not (n is Node):
				placed_ok = false
				bad.append("tab %d: control missing" % t)
			elif wc.tab_index_of(n) != t:
				placed_ok = false
				bad.append("%s on tab %d, want %d" % [(n as Node).name, wc.tab_index_of(n), t])
	if wc.tab_index_of(wc.btn_primary) != -1 or wc.btn_primary.get_parent() != tabs.get_parent():
		placed_ok = false
		bad.append("primary button not pinned outside the tabs")
	if wc.lb_turn_stream_off_note != null and not wc.lb_turn_stream_off_note.text.contains("Advanced"):
		placed_ok = false
		bad.append("Turn Stream Off note doesn't point to Advanced")

	# --- fixed height ---
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()
	var needs: PackedStringArray = []
	for i: int in tabs.get_tab_count():
		needs.append("%s=%.0f" % [titles[i] if i < titles.size() else str(i), wc.tab_page_needed_height(i)])
	var height_ok: bool = natural0 >= RSWinConfig.CONFIG_WINDOW_HEIGHT and natural0 <= RSWinConfig.CONFIG_WINDOW_MAX_HEIGHT
	if not height_ok:
		bad.append("natural_height %d outside %d..%d" % [natural0, RSWinConfig.CONFIG_WINDOW_HEIGHT, RSWinConfig.CONFIG_WINDOW_MAX_HEIGHT])

	# --- every tab shown, every drawer toggled ---
	var outside0 := _tabs_outside_rects(wc)
	var drawers := {
		RSWinConfig.TAB_START: wc.btn_twitch_credentials_drawer,
		RSWinConfig.TAB_MEDIA: wc.btn_custom_media_drawer,
		RSWinConfig.TAB_ADVANCED: wc.btn_obs_drawer,
	}
	var visited: PackedStringArray = []
	for i: int in [1, 2, 3, 4, 0, 4, 2, 0]:
		wc.select_tab(i)
		await _physics_frames(2)
		await get_tree().process_frame
		var page := tabs.get_tab_control(i) as ScrollContainer
		var vbar_shown: bool = page.get_v_scroll_bar().visible
		var fits: bool = wc.tab_page_needed_height(i) <= page.size.y + 0.5
		var primary_ok: bool = wc.btn_primary.is_visible_in_tree()
		var moved := _rects_problem(outside0, _tabs_outside_rects(wc))
		if not page.is_visible_in_tree() or vbar_shown or not fits or not primary_ok or not moved.is_empty() or wc.size != size0:
			bad.append("tab %d: visible=%s vbar=%s fits=%s(need %.1f page %.1f) primary_visible=%s moved='%s' size %s" % [
				i, page.is_visible_in_tree(), vbar_shown, fits, wc.tab_page_needed_height(i), page.size.y, primary_ok, moved, wc.size])
		visited.append(str(i))
		if drawers.has(i) and not visited.slice(0, visited.size() - 1).has(str(i)):
			var d: Button = drawers[i]
			d.button_pressed = true
			await _physics_frames(3)
			await get_tree().process_frame
			var moved_open := _rects_problem(outside0, _tabs_outside_rects(wc))
			var size_open: Vector2i = wc.size
			d.button_pressed = false
			await _physics_frames(3)
			await get_tree().process_frame
			var moved_closed := _rects_problem(outside0, _tabs_outside_rects(wc))
			if not moved_open.is_empty() or not moved_closed.is_empty() or size_open != size0 or wc.size != size0 \
					or page.get_v_scroll_bar().visible:
				bad.append("tab %d drawer: moved_open='%s' moved_closed='%s' size %s/%s vbar_after_close=%s" % [
					i, moved_open, moved_closed, size_open, wc.size, page.get_v_scroll_bar().visible])
	var same_size: bool = wc.size == size0 and wc.natural_height == natural0 and _config_resized_shown.size() == resizes0
	if not same_size:
		bad.append("window %s -> %s natural %d -> %d shown_resizes +%d" % [size0, wc.size, natural0, wc.natural_height,
			_config_resized_shown.size() - resizes0])

	# --- one setting per tab persists ---
	var path := RSSettings.get_settings_filepath()
	RS.save_settings()
	var base := _settings_storage_snapshot(_reload_settings(path))
	var names0: bool = s.names_on_screen_enabled
	var slots0: bool = s.slots_widget_enabled
	var discord0: String = s.discord_url
	var tso0: bool = s.turn_stream_off_power_up_enabled
	var host0: String = s.obs_websocket_url
	const DISCORD := "https://discord.gg/smokeTabs"
	const HOST := "127.0.0.2"
	wc.select_tab(RSWinConfig.TAB_START)
	wc.ck_names_on_screen.button_pressed = not names0
	wc.select_tab(RSWinConfig.TAB_WIDGETS)
	wc.ck_slots_widget.button_pressed = not slots0
	wc.select_tab(RSWinConfig.TAB_MEDIA)
	wc.ln_discord_url.text = DISCORD
	wc.ln_discord_url.text_submitted.emit(DISCORD)
	wc.select_tab(RSWinConfig.TAB_INTERACTIONS)
	wc.ck_turn_stream_off_power_up.button_pressed = true
	wc.select_tab(RSWinConfig.TAB_ADVANCED)
	wc.ln_obs_host.text = HOST
	wc.ln_obs_host.text_submitted.emit(HOST)
	await _physics_frames(2)
	var no_obs: bool = RS.no_obs_ws._ws == null and not RS.overlay_active
	RS._flush_settings_save()
	var disk := _reload_settings(path)
	var mem_ok: bool = s.names_on_screen_enabled == (not names0) and s.slots_widget_enabled == (not slots0) \
		and s.discord_url == DISCORD and s.turn_stream_off_power_up_enabled and s.obs_websocket_url == HOST
	var disk_ok: bool = disk != null and disk.names_on_screen_enabled == (not names0) and disk.slots_widget_enabled == (not slots0) \
		and disk.discord_url == DISCORD and disk.turn_stream_off_power_up_enabled and disk.obs_websocket_url == HOST
	var changed_keys := ["names_on_screen_enabled", "slots_widget_enabled", "discord_url", "turn_stream_off_power_up_enabled", "obs_websocket_url"]
	var others: PackedStringArray = []
	for k: String in _settings_snapshot_differs(base, _settings_storage_snapshot(disk)):
		if not changed_keys.has(k):
			others.append(k)
	disk = null
	# Restore, through the same controls.
	wc.ck_names_on_screen.button_pressed = names0
	wc.ck_slots_widget.button_pressed = slots0
	wc.ln_discord_url.text = discord0
	wc.ln_discord_url.text_submitted.emit(discord0)
	wc.ck_turn_stream_off_power_up.button_pressed = tso0
	wc.ln_obs_host.text = host0
	wc.ln_obs_host.text_submitted.emit(host0)
	RS._flush_settings_save()
	var restored := _settings_snapshot_differs(base, _settings_storage_snapshot(_reload_settings(path)))
	wc.select_tab(RSWinConfig.TAB_START)
	await _physics_frames(2)
	var persist_ok: bool = mem_ok and disk_ok and others.is_empty() and restored.is_empty() and no_obs
	if not persist_ok:
		bad.append("persist: memory=%s disk=%s other_keys_changed=%s restored_diff=%s no_obs_connection_before_start=%s" % [
			mem_ok, disk_ok, others, restored, no_obs])

	# --- the keyboard preview timer is cancelled on hide ---
	var sl: HSlider = wc.sl_effects_volume
	var pct0: int = roundi(sl.value)
	await _wait(RSWinConfig.EFFECTS_VOLUME_PREVIEW_SETTLE_S + 0.1)
	wc.cancel_effects_volume_preview()
	var count0: int = wc.effects_volume_preview_count
	sl.value = pct0 - 1 if pct0 > 0 else pct0 + 1 # value_changed, as a key press does
	var pending: bool = wc.is_effects_volume_preview_pending()
	wc.hide()
	var cancelled: bool = not wc.is_effects_volume_preview_pending()
	await _wait(RSWinConfig.EFFECTS_VOLUME_PREVIEW_SETTLE_S + 0.25)
	var none_fired: bool = wc.effects_volume_preview_count == count0
	wc.show()
	await _physics_frames(2)
	sl.value = pct0
	wc.cancel_effects_volume_preview()
	RS._flush_settings_save()
	var timer_ok: bool = pending and cancelled and none_fired and wc.visible and s.effects_volume_percent == pct0 \
		and wc.size == size0
	if not timer_ok:
		bad.append("preview timer: pending_after_key=%s cancelled_on_hide=%s none_fired=%s shown_again=%s volume_restored=%s" % [
			pending, cancelled, none_fired, wc.visible, s.effects_volume_percent == pct0])

	_report(NAME, shown and titles_ok and bar_ok and placed_ok and height_ok and same_size and persist_ok and timer_ok \
			and bad.is_empty(),
		"shown=%s titles=%s tab_bar_fits=%s placed=%s window=%s natural=%d (target %d, max %d; old single page ~1094) tallest=%s needs=[%s] visited=%s same_size=%s persist=%s preview_cancelled_on_hide=%s%s" % [
		shown, titles_ok, bar_ok, placed_ok, wc.size, natural0, RSWinConfig.CONFIG_WINDOW_HEIGHT,
		RSWinConfig.CONFIG_WINDOW_MAX_HEIGHT, titles[wc.tallest_tab()] if wc.tallest_tab() < titles.size() else "?",
		", ".join(needs), ",".join(visited), same_size, persist_ok, timer_ok,
		"" if bad.is_empty() else " | " + "; ".join(bad)])


## Settings warning band (bug: an empty band above the first row). Clean data
## dir, so there is no warning: the label exists but is hidden and NOT inside
## the content container (the outer box above the tabs), so it can't take
## layout space; the tabs are the first visible row of that box, and the Start
## tab's first row (the Twitch app credentials drawer button) is at the top of
## its page (|y - page top padding| <= 2 px). The window height set before it
## was shown (fit_to_content, measured on the hidden window) matches the
## content as laid out now: natural_height is the larger of
## RSWinConfig.CONFIG_WINDOW_HEIGHT and content_height() (the tallest tab, all
## drawers collapsed), and size.y is that, capped to the usable screen when
## there is one (all +-2 px), so no empty strip is left at the top or bottom.
## The warning case (visible, in the container, first row) is checked by
## upgrade_corrupt / upgrade_wrong_type (ui_warning in tests/upgrade_check.gd).
func _test_config_warning_band() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	await _physics_frames(2)
	var warn: Label = wc.lb_settings_warning
	var vb := wc.tabs.get_parent() as Container
	var no_block: bool = not RS.loader.is_settings_save_blocked()
	var hidden: bool = warn != null and not warn.is_visible_in_tree() and warn.text.is_empty()
	var out_of_layout: bool = warn != null and warn.get_parent() != vb and not vb.is_ancestor_of(warn)
	var first_visible: Control = null
	for c in vb.get_children():
		if c is Control and (c as Control).visible:
			first_visible = c as Control
			break
	var tabs_first: bool = first_visible == wc.tabs
	var start_first: Control = null
	for c in wc.vb_start.get_children():
		if c is Control and (c as Control).visible:
			start_first = c as Control
			break
	var drawer_first: bool = start_first == wc.btn_twitch_credentials_drawer
	var first_y: float = wc.vb_start.position.y + (start_first.position.y if start_first != null else 999.0)
	var page := wc.tabs.get_tab_control(RSWinConfig.TAB_START) as ScrollContainer
	var page_top: float = page.get_theme_stylebox(&"panel").get_margin(SIDE_TOP) if page.has_theme_stylebox(&"panel") else 0.0
	var first_top: bool = absf(first_y - page_top) <= 2.0
	# Window height (set before the window was shown) vs the visible content,
	# laid out by now (await above).
	var content_h: int = maxi(maxi(wc.content_height(), RSWinConfig.CONFIG_WINDOW_HEIGHT), wc.min_size.y)
	var usable := DisplayServer.screen_get_usable_rect(wc.current_screen)
	if DisplayServer.get_name() == "Wayland":
		usable = Rect2i(Vector2i.ZERO, DisplayServer.screen_get_size(RSDisplay.overlay_screen_index()))
	var has_screen: bool = usable.size.x > 0 and usable.size.y > 0
	var deco_h: int = wc.get_size_with_decorations().y - wc.size.y
	var natural: int = wc.natural_height
	var expect_h: int = maxi(mini(natural, usable.size.y - deco_h), wc.min_size.y) if has_screen else natural
	# Capped on a small screen, the outer scrollbar narrows the rows and the
	# autowrapped labels may re-wrap after the fit measured, so natural vs the
	# current content is only compared when everything fits.
	var vbar_visible: bool = wc.scr_config.get_v_scroll_bar().visible
	var fit_ok: bool = natural > 0 and absi(wc.size.y - expect_h) <= 2 \
		and (vbar_visible or absi(natural - content_h) <= 2)
	_report("config_warning_band", no_block and hidden and out_of_layout and tabs_first and drawer_first and first_top and fit_ok,
		"no_save_block=%s warning_hidden=%s warning_outside_container=%s first_row=%s start_first_row=%s start_first_y=%.1f(page top %.1f) fit=%s(win_h %d expect %d natural %d content %d vbar %s)" % [
		no_block, hidden, out_of_layout, str(first_visible.name) if first_visible != null else "none",
		str(start_first.name) if start_first != null else "none", first_y, page_top,
		fit_ok, wc.size.y, expect_h, natural, content_h, vbar_visible])


## The band under the config window's title bar, drawn as at 44d70fa: the
## config panel and its scroll container have no "panel" style override, so they
## draw the theme's own styles (the config window's win_config_theme.tres, or
## ui/ridiculous_stream_main.theme where it has none; PR #51's flat-top copies
## are gone);
## pnl_config starts at y 0 and spans the window; scr sits right under the
## panel style's top margin and the margin container keeps its 16 px top margin,
## so the first row is where it was. Headless (embedded window) this can't show
## what the compositor draws next to a native title bar: that needs
## tests/config_capture on a real display and a look on Wayland/Windows.
func _test_config_top_edge() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var pnl := wc.get_node(^"pnl_config") as Control
	var scr: ScrollContainer = wc.scr_config
	var mrg := wc.get_node(^"pnl_config/scr/mrg") as MarginContainer
	var no_override: bool = not pnl.has_theme_stylebox_override(&"panel") \
		and not scr.has_theme_stylebox_override(&"panel")
	# The config window's own theme (win_config_theme.tres) when it has one.
	var theme: Theme = wc.theme if wc.theme != null else RS.theme
	var theme_pnl: StyleBox = theme.get_stylebox(&"panel", &"PanelContainer") \
		if theme != null and theme.has_stylebox(&"panel", &"PanelContainer") else null
	var theme_scr: StyleBox = theme.get_stylebox(&"panel", &"ScrollContainer") \
		if theme != null and theme.has_stylebox(&"panel", &"ScrollContainer") else null
	var pnl_style: StyleBox = pnl.get_theme_stylebox(&"panel")
	var scr_style: StyleBox = scr.get_theme_stylebox(&"panel")
	var theme_styles: bool = (theme_pnl == null or pnl_style == theme_pnl) \
		and (theme_scr == null or scr_style == theme_scr)
	var at_top: bool = absf(pnl.position.y) <= 0.5 and absf(pnl.size.x - wc.size.x) <= 1.0 \
		and absf(pnl.size.y - wc.size.y) <= 1.0
	var pnl_top: float = pnl_style.get_margin(SIDE_TOP) if pnl_style != null else 0.0
	var scr_ok: bool = absf(scr.position.y - pnl_top) <= 0.5
	var mrg_ok: bool = mrg.get_theme_constant(&"margin_top") == 16
	_report("config_top_edge", no_override and theme_styles and at_top and scr_ok and mrg_ok,
		"no_override=%s theme_styles=%s panel_at_top_full_size=%s(pnl %s/%s win %s) scr_y=%.1f(expect %.1f) mrg_top=%d theme_PanelContainer.panel={%s} theme_ScrollContainer.panel={%s}" % [
		no_override, theme_styles, at_top, pnl.position, pnl.size, wc.size, scr.position.y, pnl_top,
		mrg.get_theme_constant(&"margin_top"), describe_top_edge(theme_pnl), describe_top_edge(theme_scr)])


## The config window is opaque (transparent and transparent_bg off, while the
## root stays transparent) and pnl_config covers the whole client rect:
## full-rect anchors, zero offsets, size == window size == viewport visible size.
func _test_config_opaque() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var opaque: bool = not wc.transparent and not wc.transparent_bg and not wc.get_flag(Window.FLAG_TRANSPARENT)
	var root_transparent: bool = get_tree().root.transparent_bg
	var pnl := wc.get_node(^"pnl_config") as Control
	var client := Vector2(wc.get_visible_rect().size)
	var covered: bool = pnl.anchor_left == 0.0 and pnl.anchor_top == 0.0 and pnl.anchor_right == 1.0 and pnl.anchor_bottom == 1.0 \
		and pnl.offset_left == 0.0 and pnl.offset_top == 0.0 and pnl.offset_right == 0.0 and pnl.offset_bottom == 0.0 \
		and pnl.position.is_zero_approx() and pnl.size.distance_to(Vector2(wc.size)) <= 1.0 and pnl.size.distance_to(client) <= 1.0
	_report("config_opaque", opaque and root_transparent and covered,
		"opaque=%s(transparent %s transparent_bg %s) root_transparent_bg=%s covered=%s(pnl %s+%s offsets %s win %s client %s)" % [
		opaque, wc.transparent, wc.transparent_bg, root_transparent,
		covered, pnl.position, pnl.size, [pnl.offset_left, pnl.offset_top, pnl.offset_right, pnl.offset_bottom], wc.size, client])


## Regression check for the see-through strip under the config window's title
## bar (Wayland): from launch until now the config window was never resized
## while shown, with no exceptions. It runs after config_twitch_button, so the
## connect results shown in the Twitch button (success, errors, a long error,
## hide/show) are covered too. It is created hidden (RSWinConfig._init), sized
## to its content by fit_to_content() and only then shown, so the native window
## is created at its final size, as at 44d70fa (where the shown window kept the
## size it was mapped with). The per-row size.y estimates, the late height fit
## and the under-button Twitch note's grow/shrink (PR #54, removed) all resized
## the shown window; the strip came with the first. The one size_changed that
## does not count is the same-size one the engine fires when the window is
## shown (_on_config_visibility_changed). Also: it is shown now, at
## natural_height (capped to the usable screen when there is one). Headless the
## window is embedded, so this proves what the scripts do; it can't show what a
## compositor draws next to a native title bar.
func _test_config_shown_once() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	if wc.size_changed.is_connected(_on_config_size_changed):
		wc.size_changed.disconnect(_on_config_size_changed)
	if wc.visibility_changed.is_connected(_on_config_visibility_changed):
		wc.visibility_changed.disconnect(_on_config_visibility_changed)
	var never_resized: bool = _config_resized_shown.is_empty()
	var usable := DisplayServer.screen_get_usable_rect(wc.current_screen)
	if DisplayServer.get_name() == "Wayland":
		usable = Rect2i(Vector2i.ZERO, DisplayServer.screen_get_size(RSDisplay.overlay_screen_index()))
	var has_screen: bool = usable.size.x > 0 and usable.size.y > 0
	var deco_h: int = wc.get_size_with_decorations().y - wc.size.y
	var natural: int = wc.natural_height
	var expect_h: int = maxi(mini(natural, usable.size.y - deco_h), wc.min_size.y) if has_screen else natural
	var size_ok: bool = natural >= wc.min_size.y and wc.size.y == expect_h
	_report("config_shown_once", never_resized and wc.visible and size_ok,
		"resized_while_shown=%s visible=%s size=%s natural=%d expect_h=%d" % [
		_config_resized_shown, wc.visible, wc.size, natural, expect_h])


## config_tab_spacing: the five tabs sit evenly on the tab bar: the gap left
## of "Start" (from the tab bar background's left edge, i.e. the
## TabContainer's), every gap between two adjacent tabs and the gap right of
## "Advanced" (to the TabContainer's right edge), measured from the TabBar's
## laid-out tab rects (RSWinConfig.tab_gaps), are all equal within 2 px (integer
## pixels can leave the outer two up to 2 px off), every inner gap is exactly
## the same, none is below RSWinConfig.TAB_GAP, and tabs + gaps span the
## TabContainer exactly. Measured with Start, Advanced and Widgets & Banners
## selected (the selected tab has its own style), Start shown again after. The
## mechanism is the TabContainer's own overrides (tabbar_background copy with
## no left margin, side_margin = left gap, tab_separation = inner gap, style
## right margin = right gap); the window is not resized (config_shown_once).
func _test_config_tab_spacing() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var tabs: TabContainer = wc.tabs
	var size0: Vector2i = wc.size
	var bad: PackedStringArray = []
	var all_gaps: PackedStringArray = []
	var spread_max: float = 0.0
	for t: int in [RSWinConfig.TAB_START, RSWinConfig.TAB_ADVANCED, RSWinConfig.TAB_WIDGETS, RSWinConfig.TAB_START]:
		wc.select_tab(t)
		await _physics_frames(2)
		await get_tree().process_frame
		var gaps: PackedFloat32Array = wc.tab_gaps()
		var problem := _tab_gaps_problem(wc, gaps)
		spread_max = maxf(spread_max, _gaps_spread(gaps))
		all_gaps.append("tab%d=%s" % [t, Array(gaps)])
		if not problem.is_empty():
			bad.append("tab %d selected: %s" % [t, problem])
	var bg: StyleBox = tabs.get_theme_stylebox(&"tabbar_background")
	var gaps_now: PackedFloat32Array = wc.tab_gaps()
	var mech_ok: bool = tabs.has_theme_stylebox_override(&"tabbar_background") and bg != null \
		and is_zero_approx(bg.content_margin_left) and gaps_now.size() >= 3 \
		and tabs.tab_alignment == TabBar.ALIGNMENT_LEFT \
		and absf(gaps_now[0] - tabs.get_theme_constant(&"side_margin")) <= 0.5 \
		and absf(gaps_now[1] - tabs.get_theme_constant(&"tab_separation")) <= 0.5 \
		and absf(gaps_now[gaps_now.size() - 1] - bg.content_margin_right) <= 0.5
	if not mech_ok:
		bad.append("overrides: bg_override=%s bg_left=%s side_margin=%d tab_separation=%d bg_right=%s alignment=%d" % [
			tabs.has_theme_stylebox_override(&"tabbar_background"), bg.content_margin_left if bg != null else -1.0,
			tabs.get_theme_constant(&"side_margin"), tabs.get_theme_constant(&"tab_separation"),
			bg.content_margin_right if bg != null else -1.0, tabs.tab_alignment])
	if wc.size != size0:
		bad.append("window %s -> %s" % [size0, wc.size])
	var tabs_x: float = tabs.get_global_rect().position.x
	_report("config_tab_spacing", bad.is_empty(),
		"gaps(left,inner...,right)=[%s] spread_max=%.1f tab_gap_min=%d tabs_w=%.0f titles_w=%d tab_bar_left_in_window=%.0f window=%s%s" % [
		"; ".join(all_gaps), spread_max, RSWinConfig.TAB_GAP, tabs.size.x, wc.tab_titles_width(), tabs_x, wc.size,
		"" if bad.is_empty() else " | " + "; ".join(bad)])


## Largest minus smallest gap.
func _gaps_spread(gaps: PackedFloat32Array) -> float:
	if gaps.is_empty():
		return INF
	var lo: float = INF
	var hi: float = -INF
	for g: float in gaps:
		lo = minf(lo, g)
		hi = maxf(hi, g)
	return hi - lo


## Why the laid-out tab gaps are not even ("" when they are): see
## config_tab_spacing.
func _tab_gaps_problem(wc: RSWinConfig, gaps: PackedFloat32Array) -> String:
	var tabs: TabContainer = wc.tabs
	var n: int = tabs.get_tab_count()
	if gaps.size() != n + 1:
		return "%d gaps for %d tabs" % [gaps.size(), n]
	var out: PackedStringArray = []
	if _gaps_spread(gaps) > 2.0:
		out.append("uneven %s (spread %.1f > 2)" % [Array(gaps), _gaps_spread(gaps)])
	for i: int in range(1, gaps.size() - 1):
		if absf(gaps[i] - gaps[1]) > 0.5:
			out.append("inner gaps differ %s" % [Array(gaps)])
			break
	for g: float in gaps:
		if g < RSWinConfig.TAB_GAP - 0.5:
			out.append("gap %.1f < %d" % [g, RSWinConfig.TAB_GAP])
			break
	var sum_g: float = 0.0
	for g: float in gaps:
		sum_g += g
	if absf(wc.tab_titles_width() + sum_g - tabs.size.x) > 1.0:
		out.append("tabs %d + gaps %.1f != tab bar %.1f" % [wc.tab_titles_width(), sum_g, tabs.size.x])
	if absf(wc.tab_bar_target_width() - tabs.size.x) > 1.0:
		out.append("tab bar %.1f, expected %.1f from the window width" % [tabs.size.x, wc.tab_bar_target_width()])
	if wc.scr_config.get_h_scroll_bar().visible:
		out.append("horizontal scrollbar shown")
	return "; ".join(out)


## config_twitch_channel_tooltip: with a channel known
## (RS.settings.broadcaster_name) the Connect with Twitcher button's tooltip
## names it ("Channel: <login>"), so it shows on hover without opening the
## credentials drawer; with none it has no channel line; refreshed through
## refresh_twitch_identity (what a sign-in calls). The channel is restored
## (in memory only, nothing saved) and the window size is unchanged.
func _test_config_twitch_channel_tooltip() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	var saved: String = s.broadcaster_name
	var size0: Vector2i = wc.size
	const LOGIN := "rso_smoke_tip_channel"
	s.broadcaster_name = LOGIN
	wc.refresh_twitch_identity()
	var tip_named: String = wc.btn_connect_twitch.tooltip_text
	var named: bool = tip_named.contains("Channel: " + LOGIN) and wc.lb_twitch_login.text == LOGIN
	s.broadcaster_name = ""
	wc.refresh_twitch_identity()
	var tip_none: String = wc.btn_connect_twitch.tooltip_text
	var none: bool = not tip_none.contains("Channel:") and not tip_none.is_empty()
	s.broadcaster_name = saved
	wc.refresh_twitch_identity()
	var tip_back: String = wc.btn_connect_twitch.tooltip_text
	var restored: bool = s.broadcaster_name == saved and (tip_back.contains("Channel: " + saved.strip_edges())
		if not saved.strip_edges().is_empty() else not tip_back.contains("Channel:"))
	var same_size: bool = wc.size == size0
	_report("config_twitch_channel_tooltip", named and none and restored and same_size,
		"named=%s none=%s restored=%s same_size=%s tip_named='%s'" % [
		named, none, restored, same_size, tip_named.c_escape()])


## config_height_lock: the config window's height is locked to its fitted
## height (min_size.y == max_size.y == size.y, set before it was shown) while
## the width can grow (max_size.x far beyond the window) but not shrink below
## the fitted width (min_size.x, set by lock_height, so the tab bar is never
## clipped): set wider (as a user's drag does) it takes the new width with the
## same height and the tab gaps follow (still even, wider than before, no
## horizontal scrollbar); a taller or shorter size is clamped back to the
## locked height; a narrower one back to min_size.x with the tab gaps still
## even; set back to the original size it lays out as before. Runs
## after config_shown_once, which found no shown resize up to there
## (resized_while_shown=[] is re-checked here).
func _test_config_height_lock() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	await _physics_frames(2)
	var bad: PackedStringArray = []
	var size0: Vector2i = wc.size
	var never_resized: bool = _config_resized_shown.is_empty()
	if not never_resized:
		bad.append("resized_while_shown=%s" % [_config_resized_shown])
	var lock_ok: bool = wc.visible and wc.min_size.y == size0.y and wc.max_size.y == size0.y \
		and wc.max_size.x > size0.x * 2 and wc.min_size.x <= size0.x and wc.min_size.x > 420 and wc.is_height_locked()
	if not lock_ok:
		bad.append("limits min %s max %s size %s" % [wc.min_size, wc.max_size, size0])
	var gaps0: PackedFloat32Array = wc.tab_gaps()
	# Wider, as a drag does.
	var wide := Vector2i(size0.x + 120, size0.y)
	wc.size = wide
	await _physics_frames(3)
	await get_tree().process_frame
	var size_wide: Vector2i = wc.size
	var gaps_wide: PackedFloat32Array = wc.tab_gaps()
	var gaps_problem := _tab_gaps_problem(wc, gaps_wide)
	var wider_ok: bool = size_wide == wide and gaps_problem.is_empty() and gaps_wide.size() == gaps0.size() \
		and gaps_wide.size() > 1 and gaps0.size() > 1 and gaps_wide[1] > gaps0[1]
	if not wider_ok:
		bad.append("wider: asked %s got %s gaps %s -> %s %s" % [wide, size_wide, Array(gaps0), Array(gaps_wide), gaps_problem])
	# Taller / shorter: clamped to the locked height.
	wc.size = Vector2i(wide.x, size0.y + 80)
	var taller: Vector2i = wc.size
	wc.size = Vector2i(wide.x, size0.y - 80)
	var shorter: Vector2i = wc.size
	await _physics_frames(2)
	var clamp_ok: bool = taller.y == size0.y and shorter.y == size0.y and wc.size.y == size0.y
	if not clamp_ok:
		bad.append("height not locked: taller -> %s shorter -> %s now %s" % [taller, shorter, wc.size])
	# Narrower than the fitted width: clamped to min_size.x, tab bar uncut.
	wc.size = Vector2i(wc.min_size.x - 80, size0.y)
	await _physics_frames(3)
	await get_tree().process_frame
	var narrower: Vector2i = wc.size
	var gaps_narrow_problem := _tab_gaps_problem(wc, wc.tab_gaps())
	if narrower.x != wc.min_size.x or narrower.y != size0.y or not gaps_narrow_problem.is_empty():
		bad.append("narrower: got %s (min %s) %s" % [narrower, wc.min_size, gaps_narrow_problem])
	# Back to the fitted size.
	wc.size = size0
	await _physics_frames(3)
	await get_tree().process_frame
	var gaps_back: PackedFloat32Array = wc.tab_gaps()
	var back_ok: bool = wc.size == size0 and gaps_back == gaps0 and wc.is_height_locked()
	if not back_ok:
		bad.append("back: size %s (want %s) gaps %s (were %s)" % [wc.size, size0, Array(gaps_back), Array(gaps0)])
	_report("config_height_lock", bad.is_empty(),
		"size=%s min=%s max=%s wider=%s gaps %s -> %s taller->%s shorter->%s resized_while_shown=%s%s" % [
		size0, wc.min_size, wc.max_size, size_wide, Array(gaps0), Array(gaps_wide), taller, shorter,
		_config_resized_shown, "" if bad.is_empty() else " | " + "; ".join(bad)])


## The parts of a style that draw at or above its top edge, for the logs (also
## used by tests/config_capture.gd).
static func describe_top_edge(sb: StyleBox) -> String:
	if sb == null:
		return "none"
	if sb is StyleBoxFlat:
		var f := sb as StyleBoxFlat
		return "StyleBoxFlat bg=%s border_top=%d border_color=%s expand_top=%.1f radius_top=%d/%d content_top=%.1f" % [
			f.bg_color.to_html(), f.border_width_top, f.border_color.to_html(), f.expand_margin_top,
			f.corner_radius_top_left, f.corner_radius_top_right, f.content_margin_top]
	if sb is StyleBoxTexture:
		return "StyleBoxTexture expand_top=%.1f" % (sb as StyleBoxTexture).expand_margin_top
	return sb.get_class()


## RSMain.main_window_hold_for() for every platform (pure, so headless can check
## all of them), plus what this run actually used.
func _test_main_window_hold_policy() -> void:
	_begin()
	var cases := [
		["Windows", true, true, RSMain.HOLD_MINIMIZED],
		["X11", true, true, RSMain.HOLD_MINIMIZED],
		["macOS", true, true, RSMain.HOLD_MINIMIZED],
		["Wayland", true, true, RSMain.HOLD_NO_INPUT],
		["Wayland", false, true, RSMain.HOLD_NONE],
		["headless", true, true, RSMain.HOLD_NONE],
		["X11", true, false, RSMain.HOLD_NONE],
		["Windows", true, false, RSMain.HOLD_NONE],
	]
	var bad: PackedStringArray = []
	for c in cases:
		var got: String = RSMain.main_window_hold_for(c[0], c[1], c[2])
		if got != c[3]:
			bad.append("%s/overlay=%s/native=%s->%s(want %s)" % [c[0], c[1], c[2], got, c[3]])
	var this_run: String = RSMain.main_window_hold_for(DisplayServer.get_name(), RSDisplay.supports_desktop_overlay(),
		not RS.win_config.is_embedded())
	var ok: bool = bad.is_empty() and RS.main_window_hold == this_run
	_report("main_window_hold_policy", ok, "table=%s this_run=%s(%s, config_embedded=%s)%s" % [
		"ok" if bad.is_empty() else "BAD", RS.main_window_hold, DisplayServer.get_name(), RS.win_config.is_embedded(),
		"" if bad.is_empty() else " " + ", ".join(bad)])


## The main window's hold state (RSMain._hold_main_window). `held` is what the
## state must be. Headless the hold is "none", so only the state is checked;
## where it is "minimized" the window mode is checked too, and "no_input" checks
## RSMousePass.hold_no_input.
func _main_window_state_ok(held: bool) -> bool:
	if RS.main_window_held != held:
		return false
	match RS.main_window_hold:
		RSMain.HOLD_MINIMIZED:
			return (get_window().mode == Window.MODE_MINIMIZED) == held
		RSMain.HOLD_NO_INPUT:
			return RS.mouse_pass.hold_no_input == held
	return true


func _main_window_state() -> String:
	return "%s held=%s mode=%d no_input=%s" % [RS.main_window_hold, RS.main_window_held, get_window().mode,
		RS.mouse_pass.hold_no_input]


## Stub of nivek's side of a (re)connect, offline (the relay has no socket in
## this test): what _on_open resets, then the stored events, then "ready".
## nivek replays only events after the overlay's cursor (hello "since" =
## _last_seq); with honor_since false it re-sends everything, so the overlay's
## own cursor rules have to skip what was already handled.
func _stub_relay_connect(backlog: Array[Dictionary], honor_since: bool = true) -> void:
	var relay: RSNivekRelay = RS.nivek_relay
	relay._reset_connection_state()
	var since: int = relay._last_seq
	for ev: Dictionary in backlog:
		if honor_since and int(ev["seq"]) <= since:
			continue
		relay._on_message(JSON.stringify({"type": "event", "event": ev}).to_utf8_buffer())
	relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())


## Startup rule (RSMain STARTUP RULE), four reports:
## - startup_before_start: right after boot only the config window is shown,
##   its primary button reads "Save & Start Overlay", nothing is started (Twitch
##   and relay start() never called, no relay socket), no event consumer is bound
##   (cheer, chat, extension, slots, goal), the summary is not loaded, nothing is
##   drawn, the root viewport is render-gated unless the config window is
##   embedded (headless), and the thanks Preview button is disabled.
## - startup_x_quits: the X of that first window (close_requested) quits the
##   app (RS.quit_hook intercepts the quit) and starts nothing.
## - startup_after_start: a paid slots spin and a paid extension SKU (probe
##   entry) wait in the stubbed relay backlog. The primary button saves the
##   settings, closes the config and starts Twitch, the relay and the consumers
##   once; the stub then replays the backlog (connect + ready): both play exactly
##   once, the cursor ends at the last backlog seq, and a reconnect that re-sends
##   the same backlog plays nothing again (2 events skipped).
## - startup_reopen: reopening the config mid-stream shows "Save & Return" and
##   the overlay keeps running (a follow alert still shows); X goes back to the
##   overlay without saving (an edited token field is reverted, no save, no
##   quit); "Save & Return" saves once and returns, still running.
func _test_startup_start() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var wc: RSWinConfig = RS.win_config
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var saved_slots_widget: bool = s.slots_widget_enabled
	var saved_relay := _goal_relay_save()
	s.slots_widget_enabled = true

	# --- before Start ---
	var boot_state: bool = not RS.overlay_active and wc.visible and not RS.btn_floating_menu.visible \
		and wc.btn_primary.text == RSWinConfig.PRIMARY_START_TEXT
	var render_ok: bool = RS.is_overlay_render_gated() == (not wc.is_embedded())
	var held_ok: bool = _main_window_state_ok(true)
	var held_state: String = _main_window_state()
	var not_started: bool = not RS.twitcher.started and not RS.twitcher.is_ready \
		and not RS.twitcher.is_connected_to_twitch and not relay.started and relay._ws == null \
		and not RS.no_obs_ws.has_socket() and RS.no_obs_ws.connect_attempts == 0
	var unbound: bool = not RS.twitcher.cheered.is_connected(c.on_cheered) \
		and not relay.cheered.is_connected(c.on_cheered) \
		and not RS.twitcher.channel_points_redeemed.is_connected(c.on_channel_points_redeemed) \
		and not relay.channel_points_redeemed.is_connected(c.on_channel_points_redeemed) \
		and not RS.followed.is_connected(c.on_followed) and not RS.raided.is_connected(c.on_raided) \
		and not RS.subscribed.is_connected(RS.summary_mng._on_subscribed) \
		and not RS.twitcher.subscribed.is_connected(RS._on_twitch_sub_raid) \
		and not relay.raided.is_connected(RS._on_relay_sub_raid) \
		and not relay.broadcaster_identity_received.is_connected(RS.apply_relay_identity) \
		and not RS.twitcher.followed.is_connected(RS._on_twitch_followed) \
		and not relay.followed.is_connected(RS._on_relay_followed) \
		and not RS.twitcher.received_chat_message.is_connected(c.on_chat) \
		and not relay.extension_interaction.is_connected(c.on_extension_interaction) \
		and not relay.slots_spun.is_connected(RS.slots.on_slots_spun) \
		and not relay.roulette_spun.is_connected(RS.roulette.on_roulette_spun) \
		and not relay.goal_updated.is_connected(RS.goal_bar.on_goal_updated) \
		and RS.summary_mng.summary == null
	var nothing_drawn: bool = _slots_layers().is_empty() and _roulette_layers().is_empty() and _event_alerts().is_empty() \
		and _thanks_layers().is_empty() and _goal_layers().is_empty() and not RS.goal_bar.is_showing()
	var preview_off: bool = wc.btn_thanks_preview != null and wc.btn_thanks_preview.disabled
	_report("startup_before_start", boot_state and render_ok and held_ok and not_started and unbound and nothing_drawn and preview_off,
		"config_only+start_button=%s render_gate_ok=%s(embedded=%s) main_window_held=%s(%s) nothing_started=%s consumers_unbound=%s nothing_drawn=%s preview_disabled=%s" % [
		boot_state, render_ok, wc.is_embedded(), held_ok, held_state, not_started, unbound, nothing_drawn, preview_off])

	# --- X on the first window quits ---
	_begin()
	var quits := [0]
	RS.quit_hook = func() -> void: quits[0] += 1
	wc.close_requested.emit()
	await _physics_frames(2)
	var quit_ok: bool = quits[0] == 1 and not RS.overlay_active and not RS.twitcher.started and not relay.started
	_report("startup_x_quits", quit_ok, "quit_calls=%d overlay_active=%s twitch_started=%s relay_started=%s" % [
		quits[0], RS.overlay_active, RS.twitcher.started, relay.started])

	# --- Save & Start Overlay, then the backlog plays once ---
	_begin()
	const PROBE := "smoke_backlog_probe"
	var probe_runs := [0]
	var slots_runs0: int = RS.slots.slots_runs
	var saves0: int = RS.loader.settings_saves_ok
	var skipped0: int = relay.events_skipped
	# Stored by nivek while the overlay was not started.
	var backlog: Array[Dictionary] = []
	_seq += 1
	backlog.append({"seq": _seq, "kind": "slots", "id": "smoke-backlog-spin",
		"data": _slots_body("win", ["seven", "seven", "seven"])})
	_seq += 1
	backlog.append({"seq": _seq, "kind": "extension", "id": "smoke-backlog-ext",
		"data": {"product_sku": PROBE, "bits": 1, "user_login": SMOKE_USER}})
	var last_seq: int = _seq
	# A Twitch connect result showing in the button when Save & Start is
	# pressed: dropped with its fade (normal label, theme colours), and the
	# window keeps its size.
	var config_size0: Vector2i = wc.size
	wc.show_twitch_result(RSWinConfig.TWITCH_RESULT_OK_TEXT, true)
	var result_tween: Tween = wc.twitch_result_tween
	var result_was_up: bool = wc.is_twitch_result_showing() and wc.btn_connect_twitch.text == RSWinConfig.TWITCH_RESULT_OK_TEXT \
		and wc.size == config_size0
	wc.btn_primary.pressed.emit()
	await _physics_frames(3)
	var result_cleared: bool = result_was_up and not wc.is_twitch_result_showing() and wc.twitch_result_tween == null \
		and result_tween != null and not result_tween.is_running() and wc.btn_connect_twitch.text == wc.twitch_button_label() \
		and _twitch_no_overrides(wc.btn_connect_twitch) and wc.size == config_size0
	var started: bool = RS.overlay_active and not wc.visible and RS.btn_floating_menu.visible \
		and not RS.is_overlay_render_gated() and RS.twitcher.started and relay.started \
		and RS.loader.settings_saves_ok == saves0 + 1 and _main_window_state_ok(false) and result_cleared
	var released_state: String = _main_window_state()
	var bound: bool = RS.twitcher.cheered.is_connected(c.on_cheered) \
		and RS.twitcher.channel_points_redeemed.is_connected(c.on_channel_points_redeemed) \
		and not relay.channel_points_redeemed.is_connected(c.on_channel_points_redeemed) \
		and _follow_router_wired() \
		and RS.twitcher.received_chat_message.is_connected(c.on_chat) \
		and relay.extension_interaction.is_connected(c.on_extension_interaction) \
		and relay.slots_spun.is_connected(RS.slots.on_slots_spun) \
		and relay.roulette_spun.is_connected(RS.roulette.on_roulette_spun) \
		and RS.summary_mng.summary != null and not wc.btn_thanks_preview.disabled
	# custom.start() built the effect tables at Start; the probe is generic.
	c.extension_effects.add(PROBE, func(_u, _d): probe_runs[0] += 1, false, RSEffects.GATE_NONE)
	c.slots_seconds_scale = SLOTS_TEST_SCALE
	_stub_relay_connect(backlog)
	var played: bool = await _until(func(): return RS.slots.slots_runs == slots_runs0 + 1 and probe_runs[0] == 1, 2.0)
	# Reconnect: the same backlog re-sent; the cursor skips both.
	_stub_relay_connect(backlog, false)
	await _physics_frames(5)
	var once: bool = played and RS.slots.slots_runs == slots_runs0 + 1 and probe_runs[0] == 1 \
		and relay.events_skipped == skipped0 + 2 and relay._last_seq == last_seq
	var idle: bool = await _slots_idle(c.slots_run_seconds(true, RSSlots.SLOTS_TIER_JACKPOT) * SLOTS_TEST_SCALE + 2.0)
	c.slots_seconds_scale = 1.0
	c.extension_effects._entries.erase(PROBE)
	_report("startup_after_start", started and bound and once and idle,
		"started+saved+main_window_released+twitch_result_cleared=%s(%s result_cleared=%s) consumers_bound=%s backlog_played_once=%s(slots_runs +%d probe_runs %d skipped +%d cursor %d/%d) slots_idle=%s" % [
		started, released_state, result_cleared, bound, once, RS.slots.slots_runs - slots_runs0, probe_runs[0], relay.events_skipped - skipped0,
		relay._last_seq, last_seq, idle])

	# --- reopen mid-stream: Save & Return, X back to the overlay ---
	_begin()
	var follow := {"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser",
		"followed_at": "2026-01-01T00:00:00Z"}
	RS.btn_floating_menu._on_btn_settings_v2_pressed()
	await _physics_frames(2)
	# Reopening the config mid-stream must not take the main window off screen.
	var reopened: bool = wc.visible and RS.overlay_active and not RS.is_overlay_render_gated() \
		and wc.btn_primary.text == RSWinConfig.PRIMARY_RETURN_TEXT and _main_window_state_ok(false)
	# The follow also runs the names effect (destructibles_names), whose label
	# renderer has no texture headless: skip it with the existing switch, as the
	# other follow/cheer checks do. It is read once at dispatch, so restoring it
	# right after keeps "Save & Return" from saving it off.
	var names_was: bool = s.names_on_screen_enabled
	s.names_on_screen_enabled = false
	_eventsub("channel.follow", follow)
	var alert_live: bool = await _until(func(): return _event_alerts().size() == 1, 1.0)
	s.names_on_screen_enabled = names_was
	var saves1: int = RS.loader.settings_saves_ok
	var token0: String = s.nivek_device_token
	wc.ln_device_token.text = "smoke-unsaved-token"
	wc.close_requested.emit()
	await _physics_frames(2)
	var x_back: bool = not wc.visible and RS.overlay_active and RS.btn_floating_menu.visible \
		and quits[0] == 1 and RS.loader.settings_saves_ok == saves1 \
		and s.nivek_device_token == token0 and wc.ln_device_token.text == token0
	RS.btn_floating_menu._on_btn_settings_v2_pressed()
	await _physics_frames(2)
	var reopened_again: bool = wc.visible and wc.btn_primary.text == RSWinConfig.PRIMARY_RETURN_TEXT
	wc.btn_primary.pressed.emit()
	await _physics_frames(2)
	var returned: bool = reopened_again and not wc.visible and RS.overlay_active and RS.btn_floating_menu.visible \
		and not RS.is_overlay_render_gated() and quits[0] == 1 and RS.loader.settings_saves_ok == saves1 + 1 \
		and _main_window_state_ok(false)
	RS.quit_hook = Callable()
	_report("startup_reopen", reopened and alert_live and x_back and returned,
		"reopen_shows_save_and_return+running+main_window_shown=%s follow_alert=%s x_back_unsaved_no_quit=%s save_and_return=%s(%s)" % [
		reopened, alert_live, x_back, returned, _main_window_state()])

	# Restore: no alerts left, settings and relay connection state as before.
	for n in _event_alerts():
		n.queue_free()
	s.slots_widget_enabled = saved_slots_widget
	_goal_relay_restore(saved_relay)
	await _physics_frames(2)


func _test_overlay_mode() -> void:
	_begin()
	RS.enter_overlay_mode() # what Save & Return / X on the reopened config window do
	await _physics_frames(3)
	var overlay_ok: bool = not RS.win_config.visible and RS.btn_floating_menu.visible and RS.mouse_tracker.is_active
	RS.btn_floating_menu._on_btn_settings_v2_pressed() # floating menu "settings" -> config mode
	await _physics_frames(2)
	var config_ok: bool = RS.win_config.visible and not RS.btn_floating_menu.visible and not RS.mouse_tracker.is_active
	RS.enter_overlay_mode()
	await _physics_frames(2)
	_report("overlay_config_switch", overlay_ok and config_ok and RS.btn_floating_menu.visible,
		"overlay_mode=%s config_mode=%s window_transparent=%s" % [overlay_ok, config_ok, get_window().get_flag(Window.FLAG_TRANSPARENT)])


func _test_panels() -> void:
	_begin()
	var menu: RSFloatingMenu = RS.btn_floating_menu
	var results: PackedStringArray = []
	var ok := true
	var cases := [
		["summary", RS.pnl_summary, menu._on_btn_summary_pressed],
		["debug", RS.debug_view, menu._on_btn_debug_pressed],
		["user_list", RS.pnl_settings, menu._on_btn_user_list_pressed],
	]
	for c in cases:
		var pnl: Control = c[1]
		var before: bool = pnl.visible
		c[2].call()
		await get_tree().process_frame
		var toggled: bool = pnl.visible != before
		c[2].call()
		await get_tree().process_frame
		var restored: bool = pnl.visible == before
		ok = ok and toggled and restored
		results.append("%s=%s" % [c[0], toggled and restored])
	_report("menu_panel_toggles", ok, " ".join(results))


## The on-screen chat panel is gone (issue #108): no node in rs_main.tscn, no RS
## property, no floating menu button, none of its files; the panels sub-menu
## lists only the settings and summary panels, and the settings panel, which
## shared a split container with it, still covers the whole overlay. That an old
## settings.tres with the panel's key still loads is settings_retired_max_messages.
func _test_chat_panel_removed() -> void:
	_begin()
	var problems := PackedStringArray()
	for node_name: String in ["%pnl_chat", "%split_chat"]:
		if RS.get_node_or_null(NodePath(node_name)) != null:
			problems.append("%s still in the main scene" % node_name)
	if "pnl_chat" in RS:
		problems.append("RS.pnl_chat still exists")
	if RS.btn_floating_menu.get_node_or_null(^"btn_chat") != null:
		problems.append("floating menu still has btn_chat")
	for path: String in ["res://instances/pnl_chat.tscn", "res://instances/pnl_chat.gd",
			"res://instances/pnl_mods.tscn", "res://instances/entries/entry_chat_message.tscn",
			"res://instances/objects/context_menu_chat.tscn"]:
		if ResourceLoader.exists(path):
			problems.append("%s still exists" % path)
	var labels := PackedStringArray()
	for child: Node in RS.btn_floating_menu.btn_panels.get_children():
		if child is Button:
			labels.append((child as Button).text)
	if RS.pnls_to_start.size() != 2 or labels != PackedStringArray(["set", "sum"]):
		problems.append("panels=%s buttons=[%s]" % [RS.pnls_to_start, ", ".join(labels)])
	if RS.pnl_settings.get_parent() != RS or RS.pnl_settings.anchor_right != 1.0 or RS.pnl_settings.anchor_bottom != 1.0:
		problems.append("settings panel is not a full-rect child of RS")
	_report("chat_panel_removed", problems.is_empty(), "panel_buttons=[%s] problems: %s" % [
		", ".join(labels), "none" if problems.is_empty() else "; ".join(problems)])


func _test_eventsub_parse() -> void:
	_begin()
	var cheer := RSTwitchEventData.create_from_event_body("channel.cheer", {"user_id": "1", "user_login": "a", "user_name": "A", "is_anonymous": false, "message": "hi", "bits": 250})
	var raid := RSTwitchEventData.create_from_event_body("channel.raid", {"from_broadcaster_user_id": "2", "from_broadcaster_user_login": "b", "from_broadcaster_user_name": "B", "viewers": 7})
	var sub := RSTwitchEventData.create_from_event_body("channel.subscribe", {"user_id": "3", "user_login": "c", "user_name": "C", "tier": "1000", "is_gift": false})
	var rew := RSTwitchEventData.create_from_event_body("channel.channel_points_custom_reward_redemption.add", _reward_body("beans", "x"))
	var pu := RSTwitchEventData.create_from_event_body("channel.custom_power_up_redemption.add", {"power_up_id": "p", "power_up_title": "jumpscare", "bits": 100})
	var ext := RSTwitchEventData.create_from_event_body("extension.bits", {"product_sku": "test_beans", "bits": 50})
	var ok: bool = cheer.bits == 250 and cheer.username == "a" and raid.viewers == 7 and raid.from_broadcaster_username == "b" \
		and sub.tier == 1000 and rew.reward_title == "beans" and rew.user_input == "x" and pu.power_up_title == "jumpscare" \
		and pu.bits == 100 and ext.product_sku == "test_beans"
	_report("event_payload_parse", ok, "cheer.bits=%d raid.viewers=%d sub.tier=%d reward='%s' power_up='%s' sku='%s'" % [
		cheer.bits, raid.viewers, sub.tier, rew.reward_title, pu.power_up_title, ext.product_sku])


## With kevin_channel_extras off (the default), Kevin's channel-specific triggers
## must do nothing, while a generic reward still works. The "kiwi" text trigger
## is not fired here: if the gate broke it would open a browser on the test box.
func _test_kevin_extras_off() -> void:
	await _settle()
	_begin()
	var default_off: bool = RS.settings.kevin_channel_extras == false
	RS.settings.kevin_channel_extras = false
	var custom_sfx: AudioStreamPlayer = RS.custom.get_node("sfx_custom")
	custom_sfx.stop()
	var vp: VideoStreamPlayer = RS.custom.video_player
	# Snapshot the player itself, not its parent: the parent is the rs_main root
	# Control, which is always visible, so it can't show whether Beer Nye ran.
	var vp_valid := is_instance_valid(vp)
	var vp_visible_before: bool = vp_valid and vp.visible
	var vp_playing_before: bool = vp_valid and vp.is_playing()
	var vp_stream_before: VideoStream = vp.stream if vp_valid else null
	var vb: VBoxContainer = RS.alert_scene.vb_cnt
	var alerts_before := vb.get_child_count()
	var bodies_before := _bodies()

	# Chat text trigger: theyagich saying "wb!" would drop 10x beans.
	var chat := TwitchChatMessage.new()
	chat.chatter_user_id = str(SMOKE_USER_ID)
	chat.chatter_user_name = "theyagich"
	chat.message = TwitchChatMessage.Message.new()
	chat.message.text = "wb!"
	RS.custom.on_chat(chat)
	# Channel-point rewards with Kevin-specific titles.
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Beer Nye!"))
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("smoke chirp"))
	# The retired "Shut down stream" reward title: no effect any more (Turn
	# Stream Off is the Power-up only). Still must stay silent.
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Shut down stream", "smoke test"))
	# Power-up title. Not a Kevin extra any more: silent here because its own
	# toggle (jumpscare_enabled) is off by default too (interactions_toggle_jumpscare
	# covers the toggle). Extension SKUs: see extension_sku_extras_off.
	_relay_frame("power_up", {"power_up_id": "smoke", "power_up_title": "jumpscare", "bits": 1, "user_login": SMOKE_USER})
	await _wait(1.0)

	var no_beans: bool = _bodies() == bodies_before
	var no_jumpscare: bool = not _jumpscare_visible() and not RS.custom.jumpscare_sfx.playing
	# Beer Nye would assign the .ogv stream, show the player and start playback.
	var no_video: bool = not vp_valid or (vp.visible == vp_visible_before \
		and vp.is_playing() == vp_playing_before and vp.stream == vp_stream_before)
	var no_alert: bool = vb.get_child_count() == alerts_before
	var no_sfx: bool = not custom_sfx.playing
	var silent: bool = no_beans and no_jumpscare and no_video and no_alert and no_sfx

	# Generic rewards are not gated: "fart" must still play with the extras off.
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("fart"))
	var generic_ok: bool = await _until(func(): return custom_sfx.playing and custom_sfx.stream != null, 1.0)
	custom_sfx.stop()

	_report("kevin_extras_off", default_off and silent and generic_ok,
		"default_off=%s no_beans=%s (%d -> %d) no_jumpscare=%s no_beer_nye=%s no_alert=%s no_smoke_chirp=%s generic_fart_plays=%s" % [
		default_off, no_beans, bodies_before, _bodies(), no_jumpscare, no_video, no_alert, no_sfx, generic_ok])


## M2: Kevin's channel-specific chat commands and the actions on his hardcoded
## OBS scene/source names are gated by kevin_channel_extras. Chat lines go to
## RSCustom.chat_hook and OBS actions to RSCustom.obs_hook (no Twitch, no OBS).
## - extras off: !c_source, !mika, !scawy, !irad, !toggle_music, !pandano,
##   "!b vex", the cig overlay / suggest-no-ads / mic / colour / Do it! actions
##   (direct calls and the four OBS rewards over EventSub) send no chat, no OBS
##   action, no sound, no body; each direct call is counted in
##   kevin_extras_refused; the floating-menu mic / Brave / pixelate buttons
##   change no OBS state; !snow still snows but without the Manadono line;
##   sync_kevin_commands lists none of KEVIN_CHAT_COMMANDS.
## - extras on: sync_kevin_commands lists exactly KEVIN_CHAT_COMMANDS (a local
##   command_received on !irad posts nothing, issue #108), !irad / !toggle_music
##   (gingerc4t line + Mozilla mute) / !pandano / Do it! / colour / cig / suggest
##   / mic (trickylady line) reach chat_hook / obs_hook, the "Do it!" reward does
##   too, "!b vex" is no longer refused, !snow posts the Manadono line; turning
##   the extras off again removes the commands.
## !c_source / !mika / !scawy are only checked refused: with the extras on they
## load sounds from the user's sfx folder, absent on the clean smoke data dir.
func _test_kevin_chat_commands_gated() -> void:
	await _settle()
	_begin()
	const NAME := "kevin_chat_commands_gated"
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var extras_was: bool = s.kevin_channel_extras
	var default_off: bool = extras_was == false
	s.kevin_channel_extras = false
	var sent: Array[String] = []
	var obs: Array = []
	c.chat_hook = func(m: String) -> void: sent.append(m)
	c.obs_hook = func(action: String, args: Array) -> void: obs.append([action, args])
	var custom_sfx: AudioStreamPlayer = RS.custom.get_node("sfx_custom")
	custom_sfx.stop()
	var tricky := RSUser.new()
	tricky.username = "trickylady"
	var ws: NoOBSWS = RS.no_obs_ws
	var obs_state0 := [ws.is_mic_muted, ws.is_brave_muted, ws.is_pixelate_on]
	RS.manadono_snow.hide()
	var bodies0 := _bodies()
	var refused0: int = c.kevin_extras_refused

	# --- extras off ---
	c.c_source()
	c.play_mika_system_of_a_down()
	c.play_scawy_dunkaccino()
	c.play_irad_being_irad()
	c.toggle_music("gingerc4t")
	c.pandano()
	c.spawn_fake_beans("", null, PackedStringArray(["vex"]))
	c.toggle_cig_overlay()
	c.suggest_no_ads()
	c._toggle_mic_mute(tricky)
	c.change_streamer_colour("#ff0000")
	c.play_doit()
	const DIRECT_CALLS := 12
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Do it!"))
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Change streamer colour", "#00ff00"))
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("remove the cig break overlay"))
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Toggle mute mic on stream"))
	RS.btn_floating_menu._on_btn_mic_pressed()
	RS.btn_floating_menu._on_btn_brave_sound_pressed()
	RS.btn_floating_menu._on_btn_pixelate_pressed()
	c.let_it_snow()
	var snow_off: bool = RS.manadono_snow.visible
	RS.manadono_snow.hide()
	await _wait(0.5)
	var refused_n: int = c.kevin_extras_refused - refused0
	var obs_state_same: bool = [ws.is_mic_muted, ws.is_brave_muted, ws.is_pixelate_on] == obs_state0
	var off_silent: bool = sent.is_empty() and obs.is_empty() and not custom_sfx.playing and _bodies() == bodies0 \
		and refused_n == DIRECT_CALLS and obs_state_same and snow_off and RSCustom.beans_variant_refused("vex")
	var off_detail := "chat=%s obs=%s sfx=%s bodies %d->%d refused=%d/%d obs_state_same=%s snow_still_generic=%s" % [
		sent, obs, custom_sfx.playing, bodies0, _bodies(), refused_n, DIRECT_CALLS, obs_state_same, snow_off]

	# --- registration follows the gate (no Twitch connection here) ---
	var added_was: bool = c._commands_added
	c._commands_added = true
	c.sync_kevin_commands()
	var none_registered: bool = c.kevin_command_names().is_empty() and not _command_registered("mika")
	s.kevin_channel_extras = true
	c.sync_kevin_commands()
	var names: PackedStringArray = c.kevin_command_names()
	var want := PackedStringArray(RSCustom.KEVIN_CHAT_COMMANDS)
	names.sort()
	want.sort()
	var all_registered: bool = names == want
	for n: String in want:
		all_registered = all_registered and _command_registered(n)
	c.sync_kevin_commands() # idempotent: no duplicates
	all_registered = all_registered and c.kevin_command_names().size() == want.size()
	sent.clear()
	for cmd: TwitchCommand in c._kevin_commands:
		if cmd.command == "irad":
			cmd.command_received.emit(SMOKE_USER, null, PackedStringArray())
	var local_silent: bool = sent.is_empty()

	# --- extras on ---
	sent.clear()
	obs.clear()
	refused0 = c.kevin_extras_refused
	c.play_irad_being_irad()
	c.toggle_music("gingerc4t")
	c.pandano()
	c.play_doit()
	c.change_streamer_colour("#ff0000")
	c.toggle_cig_overlay()
	c.suggest_no_ads()
	c._toggle_mic_mute(tricky)
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Do it!"))
	await _until(func(): return obs.size() >= 8, 1.0)
	c.let_it_snow()
	var snow_on: bool = RS.manadono_snow.visible
	RS.manadono_snow.hide()
	var actions: PackedStringArray = []
	for o: Array in obs:
		actions.append("%s%s" % [o[0], o[1]])
	var joined := " ".join(actions)
	var chat_joined := " | ".join(sent)
	var on_works: bool = c.kevin_extras_refused == refused0 and obs.size() == 8 \
		and joined.contains("toggle_input_mute[\"Mozilla\"]") and joined.contains("restart_media[\"Panda_no\"]") \
		and joined.count("restart_media[\"do_it_") == 2 and joined.contains("set_item_filter_setting[\"Cam-cutout\"") \
		and joined.contains("toggle_item_enabled[\"Overlay Stream\", \"BRB_text\"]") \
		and joined.contains("suggest_no_ads") and joined.contains("toggle_mic_mute") \
		and chat_joined.contains("cigarette break") and chat_joined.contains("C'mon gingerc4t!") \
		and chat_joined.contains("Tricky") and chat_joined.contains("twitch.tv/manadono") and snow_on \
		and not RSCustom.beans_variant_refused("vex")

	# --- off again: commands removed ---
	s.kevin_channel_extras = false
	c.sync_kevin_commands()
	await get_tree().process_frame
	var removed: bool = c.kevin_command_names().is_empty() and c._kevin_commands.is_empty()
	for n: String in want:
		removed = removed and not _command_registered(n)
	c._commands_added = added_was
	c.chat_hook = Callable()
	c.obs_hook = Callable()
	s.kevin_channel_extras = extras_was
	_report(NAME, default_off and off_silent and none_registered and all_registered and local_silent and on_works and removed,
		"default_off=%s off_silent=%s(%s) off_registers_none=%s on_registers=%s(%s) irad_local_silent=%s on_works=%s(obs=[%s] chat=[%s] snow=%s) off_again_removed=%s" % [
		default_off, off_silent, off_detail, none_registered, all_registered, names, local_silent, on_works, joined, chat_joined, snow_on, removed])


## A TwitchCommand named `cmd_name` is in the tree (TwitchCommand.ALL_COMMANDS).
func _command_registered(cmd_name: String) -> bool:
	for cmd: TwitchCommand in TwitchCommand.ALL_COMMANDS:
		if is_instance_valid(cmd) and cmd.command == cmd_name and not cmd.is_queued_for_deletion():
			return true
	return false


## M2: generic commands and effects still work with kevin_channel_extras off:
## !discord with a configured invite posts it, !knock and !d play, "!b 2" spawns
## beans, !snow snows (no Manadono line), the public Extension catalog SKUs are
## ungated, and none of it counts as a Kevin refusal.
func _test_kevin_extras_generic_commands() -> void:
	await _settle()
	_begin()
	const NAME := "kevin_extras_generic_commands"
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var extras_was: bool = s.kevin_channel_extras
	var url_was: String = s.discord_url
	s.kevin_channel_extras = false
	var sent: Array[String] = []
	c.chat_hook = func(m: String) -> void: sent.append(m)
	var refused0: int = c.kevin_extras_refused

	s.discord_url = "https://discord.gg/smokeGeneric"
	c.discord()
	var discord_ok: bool = sent.size() == 1 and sent[0] == "Join Discord: https://discord.gg/smokeGeneric"
	var custom_sfx: AudioStreamPlayer = c.get_node("sfx_custom")
	custom_sfx.stop()
	c.knock()
	var knock_ok: bool = await _until(func(): return custom_sfx.playing and custom_sfx.stream != null, 1.0)
	custom_sfx.stop()
	var d_player: AudioStreamPlayer = RS.get_node("sfx/discord")
	d_player.stop()
	c.play_discord_notification()
	var d_ok: bool = await _until(func(): return d_player.playing, 1.0)
	d_player.stop()
	var bodies0 := _bodies()
	c.spawn_fake_beans("", null, PackedStringArray(["2"]))
	var beans_ok: bool = await _until(func(): return _bodies() >= bodies0 + 2, 2.0)
	sent.clear()
	RS.manadono_snow.hide()
	c.let_it_snow()
	var snow_ok: bool = RS.manadono_snow.visible and sent.is_empty()
	RS.manadono_snow.hide()
	var skus_ok := true
	for sku: String in RSCustom.GENERIC_EXTENSION_SKUS:
		# Not behind the extras: each SKU's gate is its Interactions toggle.
		var g: StringName = c.extension_effects.gate_for(sku)
		skus_ok = skus_ok and c.extension_effects.find(sku) != null and g != RSEffects.GATE_KEVIN \
			and g == RSCustom.GENERIC_EXTENSION_SKU_GATES.get(sku, &"?")
	var not_refused: bool = c.kevin_extras_refused == refused0

	c.chat_hook = Callable()
	s.discord_url = url_was
	s.kevin_channel_extras = extras_was
	_report(NAME, discord_ok and knock_ok and d_ok and beans_ok and snow_ok and skus_ok and not_refused,
		"discord_configured=%s knock=%s d=%s b_2_beans=%s(%d -> %d) snow_no_shoutout=%s extension_skus_ungated=%s not_refused=%s" % [
		discord_ok, knock_ok, d_ok, beans_ok, bodies0, _bodies(), snow_ok, skus_ok, not_refused])


# ===================== Chat commands from nivek (issue #108) ==================
## Every canonical command in nivek's `command` frame table
## (docs/OVERLAY_RELAY.md in nivek).
const NIVEK_COMMANDS: Array[String] = ["b", "g", "laser", "zerog", "n", "nuke", "shake", "snow", "beginning", "d",
	"fart", "knock", "quack", "twist_it", "yippee", "add_me", "discord", "whostream", "c_source", "irad", "mika",
	"pandano", "scawy", "toggle_music"]


## A live `command` frame as nivek sends it, from the smoke user; `extra`
## overrides or adds fields.
func _command_frame(command: String, args: Array = [], extra: Dictionary = {}) -> void:
	var frame := {"type": "command", "command": command, "args": args, "user_id": str(SMOKE_USER_ID),
		"user_login": SMOKE_USER, "user_name": "RsoSmokeUser", "user_color": "#FF7F50", "is_mod": false,
		"is_broadcaster": false, "ts": "2026-12-24T12:00:00Z"}
	frame.merge(extra, true)
	RS.nivek_relay._on_message(JSON.stringify(frame).to_utf8_buffer())


## Everything a `command` frame must never touch.
func _command_relay_state() -> Array:
	var r: RSNivekRelay = RS.nivek_relay
	return [r._last_seq, _slots_cursor_file(), r._conn_seq, r._newest_ts, r._ready_seen, r.events_skipped,
		r.cursor_resets, r._replayed_slots.size(), r._replayed_roulette.size(), r._replayed_goal.size(),
		r._enabled_subscription_types.size(), RS.custom.paid_seen.size()]


## Swaps every handler in RSCustom.relay_commands for a recorder that appends
## [command, login, info.username, chatter id, args] to `calls`. Returns the real
## table; put it back afterwards.
func _probe_relay_commands(calls: Array) -> Dictionary[String, Callable]:
	var c: RSCustom = RS.custom
	var real: Dictionary[String, Callable] = c.relay_commands.duplicate()
	for command: String in real:
		c.relay_commands[command] = func(login: String, info: TwitchCommandInfo, args: PackedStringArray) -> void:
			calls.append([command, login, info.username, info.original_message.chatter_user_id, Array(args)])
	return real


## relay_commands_dispatch: `command` frames through RSNivekRelay._on_message.
## - table: RSCustom.relay_commands holds exactly NIVEK_COMMANDS.
## - routing (handlers swapped for recorders): each command runs its own handler
##   once with the chatter and the arguments; !whostream, !add_me and !n by an
##   unknown viewer run only while Twitch is connected, !n / !add_me without a
##   chatter never.
## - for real: "b 2" spawns 2 beans, and none with the Beans toggle off; "g 2"
##   two grenades and "g 6" none (wrapped to 0); "zerog 0.2" is clamped to 1 s;
##   "d" and "quack" play; "discord" posts the invite; "irad" is refused with
##   the Kevin extras off and posts its two lines with them on.
func _test_relay_commands_dispatch() -> void:
	await _settle()
	_begin()
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var ps: RSPhysicsScene = RS.physic_scene
	var bad: PackedStringArray = []

	var have := PackedStringArray(c.relay_commands.keys())
	var want := PackedStringArray(NIVEK_COMMANDS)
	have.sort()
	want.sort()
	if have != want:
		bad.append("table %s" % [have])

	# --- routing ---
	var calls: Array = []
	var connected_was: bool = RS.twitcher.is_connected_to_twitch
	var real: Dictionary[String, Callable] = _probe_relay_commands(calls)
	RS.twitcher.is_connected_to_twitch = true
	for command: String in NIVEK_COMMANDS:
		calls.clear()
		_command_frame(command, ["7"])
		if calls != [[command, SMOKE_USER, SMOKE_USER, str(SMOKE_USER_ID), ["7"]]]:
			bad.append("route %s %s" % [command, calls])
	calls.clear()
	_command_frame("b")
	if calls.size() != 1 or calls[0][4] != []:
		bad.append("no args %s" % [calls])
	calls.clear()
	_command_frame("n", [], {"user_login": ""})
	_command_frame("add_me", [], {"user_id": ""})
	RS.twitcher.is_connected_to_twitch = false
	_command_frame("whostream")
	_command_frame("add_me")
	_command_frame("n", [], {"user_login": "rso_smoke_stranger"})
	if not calls.is_empty():
		bad.append("not blocked %s" % [calls])
	_command_frame("n") # a known viewer needs no lookup
	if calls.size() != 1:
		bad.append("known !n %s" % [calls])
	RS.twitcher.is_connected_to_twitch = connected_was
	c.relay_commands = real

	# --- for real ---
	var beans_was: bool = s.beans_effect_enabled
	var bodies0 := _bodies()
	s.beans_effect_enabled = false
	var refused0: int = c.effect_toggle_refused
	_command_frame("b", ["2"])
	await _physics_frames(10)
	if _bodies() != bodies0 or c.effect_toggle_refused != refused0 + 1:
		bad.append("b with the toggle off")
	s.beans_effect_enabled = true
	_command_frame("b", ["2"])
	await _until(func(): return _bodies() >= bodies0 + 2, 2.0)
	await _physics_frames(10)
	if _bodies() != bodies0 + 2:
		bad.append("b 2: bodies %d -> %d" % [bodies0, _bodies()])
	s.beans_effect_enabled = beans_was

	var grenades0: int = ps.current_granades.size()
	_command_frame("g", ["6"])
	await _physics_frames(10)
	if ps.current_granades.size() != grenades0:
		bad.append("g 6 spawned")
	_command_frame("g", ["2"])
	await _until(func(): return ps.current_granades.size() >= grenades0 + 2, 2.0)
	await _physics_frames(10)
	if ps.current_granades.size() != grenades0 + 2:
		bad.append("g 2: grenades %d -> %d" % [grenades0, ps.current_granades.size()])
	# Freed before the fuse ends, so they don't blow up a later check's bodies.
	for g: RigidBody2D in ps.current_granades.duplicate():
		g.queue_free()

	var duration_was: float = ps.duration
	var ramp_was: float = ps.gravity_ramp_s
	ps.gravity_ramp_s = 0.1
	_command_frame("zerog", ["0.2"])
	await _physics_frames(2)
	if not is_equal_approx(ps.duration, 1.0) or not is_zero_approx(_gravity()):
		bad.append("zerog 0.2: duration=%.2f gravity=%.1f" % [ps.duration, _gravity()])
	if not await _until(func(): return is_equal_approx(_gravity(), ps.default_gravity), 4.0):
		bad.append("gravity not restored")
	ps.gravity_ramp_s = ramp_was
	ps.duration = duration_was

	for pair: Array in [["d", RS.get_node("sfx/discord")], ["quack", RS.get_node("sfx/quack")]]:
		var player: AudioStreamPlayer = pair[1]
		player.stop()
		_command_frame(pair[0])
		if not await _until(func(): return player.playing, 1.0):
			bad.append("%s silent" % pair[0])
		player.stop()

	var sent: Array[String] = []
	c.chat_hook = func(m: String) -> void: sent.append(m)
	var url_was: String = s.discord_url
	var extras_was: bool = s.kevin_channel_extras
	s.discord_url = "https://discord.gg/smokeRelay"
	_command_frame("discord")
	if sent.size() != 1 or sent[0] != "Join Discord: https://discord.gg/smokeRelay":
		bad.append("discord %s" % [sent])
	sent.clear()
	s.kevin_channel_extras = false
	refused0 = c.kevin_extras_refused
	_command_frame("irad")
	if not sent.is_empty() or c.kevin_extras_refused != refused0 + 1:
		bad.append("irad with the extras off %s" % [sent])
	s.kevin_channel_extras = true
	_command_frame("irad")
	if sent.size() != 2:
		bad.append("irad with the extras on %s" % [sent])
	c.chat_hook = Callable()
	s.discord_url = url_was
	s.kevin_channel_extras = extras_was

	_report("relay_commands_dispatch", bad.is_empty(), "commands=%d problems: %s" % [
		have.size(), "none" if bad.is_empty() else "; ".join(bad)])


## relay_commands_ignored: unknown and malformed `command` frames run nothing,
## raise no error and are counted (relay_commands_unknown / commands_invalid).
## relay_commands_cursor: `command` frames, good, unknown and malformed, before
## and after `ready`, leave the cursor (memory and file), the connection seq,
## held replay and paid ids alone, even with stray seq / id fields; the next
## event is still delivered and moves the cursor.
func _test_relay_commands_ignored() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var relay: RSNivekRelay = RS.nivek_relay
	var saved_relay := _goal_relay_save()
	var calls: Array = []
	var real: Dictionary[String, Callable] = _probe_relay_commands(calls)

	var state0: Array = _command_relay_state()
	var unknown0: int = c.relay_commands_unknown
	var invalid0: int = relay.commands_invalid
	var unknown: Array[String] = ["smoke_future_command", "B", "!b", "slots", "roulette", "goal"]
	for command: String in unknown:
		_command_frame(command, ["1"])
	var bad_fields: Array[Dictionary] = [{"command": null}, {"command": ""}, {"command": 5}, {"command": ["b"]},
		{"args": "2"}, {"args": null}, {"args": [2]}, {"args": {"0": "2"}}, {"user_id": 12345}, {"user_login": null},
		{"user_name": []}, {"user_color": 0}, {"is_mod": "false"}, {"is_broadcaster": 1}, {"ts": 1}]
	for extra: Dictionary in bad_fields:
		_command_frame("b", ["2"], extra)
	relay._on_message(JSON.stringify({"type": "command"}).to_utf8_buffer())
	var malformed: int = bad_fields.size() + 1
	var ignored: bool = calls.is_empty() and c.relay_commands_unknown == unknown0 + unknown.size() \
		and relay.commands_invalid == invalid0 + malformed
	_report("relay_commands_ignored", ignored, "ran=%d unknown=%d/%d malformed=%d/%d" % [calls.size(),
		c.relay_commands_unknown - unknown0, unknown.size(), relay.commands_invalid - invalid0, malformed])

	_begin()
	calls.clear()
	var untouched: bool = _command_relay_state() == state0
	_command_frame("b", ["2"])
	_command_frame("nuke", [], {"seq": 999999999, "id": "smoke-command-id"})
	untouched = untouched and calls.size() == 2 and _command_relay_state() == state0
	# On a fresh connection, before `ready`.
	relay._reset_connection_state()
	var fresh: Array = _command_relay_state()
	_command_frame("shake")
	var before_ready: bool = calls.size() == 3 and _command_relay_state() == fresh and not relay.is_ready()
	relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())
	_command_frame("shake")
	var seq: int = _relay_frame("smoke_future_kind", {})
	var next_event: bool = relay._last_seq == seq and _slots_cursor_file() == str(seq) and calls.size() == 4
	c.relay_commands = real
	_goal_relay_restore(saved_relay)
	_report("relay_commands_cursor", untouched and before_ready and next_event,
		"state_untouched=%s before_ready=%s next_event_moves_cursor=%s (sent %d, at %d)" % [
		untouched, before_ready, next_event, seq, relay._last_seq])


## relay_commands_no_double_fire: with the commands listed for !help as after a
## Twitch connect (Kevin extras on, twice: a reconnect lists nothing again), a
## chat message with each command through Twitcher's EventSub signal reaches the
## listed command (so the message does match) and runs nothing: no body, no
## grenade, no gravity change, no chat line, no OBS action, no sound, and no
## other listener is on it. RSCustom.on_chat runs nothing for "!b 3" either. The
## same "!b 3" as a relay frame then spawns exactly 3. The summary still tells
## real commands from made-up ones.
func _test_relay_commands_no_double_fire() -> void:
	await _settle()
	_begin()
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var ps: RSPhysicsScene = RS.physic_scene
	var extras_was: bool = s.kevin_channel_extras
	var added_was: bool = c._commands_added
	s.kevin_channel_extras = true
	c._commands_added = false
	c.add_commands()
	c.add_commands()
	var listed: Array[TwitchCommand] = []
	var names: PackedStringArray = []
	for cmd: TwitchCommand in TwitchCommand.ALL_COMMANDS:
		if c.relay_commands.has(cmd.command.to_lower()):
			listed.append(cmd)
			names.append(cmd.command.to_lower())
	names.sort()
	var want := PackedStringArray(NIVEK_COMMANDS)
	want.sort()
	var listed_ok: bool = names == want
	var inert := true
	var heard: Array[String] = []
	for cmd: TwitchCommand in listed:
		for conn: Dictionary in cmd.command_received.get_connections():
			inert = inert and conn["callable"] == Callable(c, &"_on_local_command")
		var heard_name: String = cmd.command.to_lower()
		cmd.command_received.connect(func(_u, _i, _a) -> void: heard.append(heard_name))

	var sent: Array[String] = []
	var obs: Array = []
	c.chat_hook = func(m: String) -> void: sent.append(m)
	c.obs_hook = func(action: String, args: Array) -> void: obs.append([action, args])
	var custom_sfx: AudioStreamPlayer = c.get_node("sfx_custom")
	var d_player: AudioStreamPlayer = RS.get_node("sfx/discord")
	var quack: AudioStreamPlayer = RS.get_node("sfx/quack")
	for player: AudioStreamPlayer in [custom_sfx, d_player, quack]:
		player.stop()
	RS.manadono_snow.hide()
	var bodies0 := _bodies()
	var grenades0: int = ps.current_granades.size()
	var gravity0 := _gravity()
	var chat := TwitchChatMessage.new()
	for command: String in NIVEK_COMMANDS:
		var text := "!" + command + (" 3" if command in ["b", "g", "laser", "zerog"] else "")
		var body := {"message": {"text": text, "fragments": []}, "chatter_user_id": str(SMOKE_USER_ID),
			"chatter_user_login": SMOKE_USER, "chatter_user_name": "RsoSmokeUser",
			"broadcaster_user_id": "1", "broadcaster_user_login": "rso_smoke_channel"}
		RS.twitcher.eventsub.event.emit(TwitchEventsubDefinition.CHANNEL_CHAT_MESSAGE.value, body)
		if command == "b":
			chat = TwitchChatMessage.from_json(body)
	c.on_chat(chat)
	await _wait(0.4)
	var heard_all: bool = heard.size() == NIVEK_COMMANDS.size()
	var silent: bool = _bodies() == bodies0 and ps.current_granades.size() == grenades0 \
		and is_equal_approx(_gravity(), gravity0) and not ps.is_nuking and not RS.manadono_snow.visible \
		and sent.is_empty() and obs.is_empty() and not custom_sfx.playing and not d_player.playing and not quack.playing
	var bodies1 := _bodies()
	_command_frame("b", ["3"])
	await _until(func(): return _bodies() >= bodies1 + 3, 2.0)
	await _physics_frames(10)
	var once: bool = _bodies() == bodies1 + 3
	var summary_ok: bool = RS.summary_mng._is_command("!nuke") and not RS.summary_mng._is_command("!smoke_not_a_command")

	for cmd: TwitchCommand in listed:
		cmd.queue_free()
	c._kevin_commands.clear()
	c._commands_added = added_was
	await get_tree().process_frame
	c.chat_hook = Callable()
	c.obs_hook = Callable()
	s.kevin_channel_extras = extras_was
	_report("relay_commands_no_double_fire", listed_ok and inert and heard_all and silent and once and summary_ok,
		"listed=%s(%d) only_noop_bound=%s heard=%d/%d local_silent=%s(bodies %d -> %d chat=%s obs=%s) relay_b_3_once=%s summary_counts=%s" % [
		listed_ok, listed.size(), inert, heard.size(), NIVEK_COMMANDS.size(), silent, bodies0, bodies1, sent, obs, once, summary_ok])


# ===================== Interactions tab toggles ===============================
# The config window's Interactions tab has three sections: Power-ups (each off
# by default, none a Kevin extra: "A mullion beanz" =
# mullion_beanz_power_up_enabled, "jumpscare" Power-up + jumpscare_woman SKU =
# jumpscare_enabled; plus Turn Stream Off, covered by turn_stream_off_*),
# Effects (each on by default: beans_effect_enabled, grenades_effect_enabled,
# fart_effect_enabled, cheer_effect_enabled) and Channel Extras
# (kevin_channel_extras).
const INTERACTIONS_POWER_UP_KEYS: Array[StringName] = [&"mullion_beanz_power_up_enabled", &"jumpscare_enabled"]
const INTERACTIONS_EFFECT_KEYS: Array[StringName] = [&"beans_effect_enabled", &"grenades_effect_enabled",
	&"fart_effect_enabled", &"cheer_effect_enabled"]


## config_interactions_sections (on the shown config window, before
## config_shown_once so it covers this too): the three section captions use the
## RSConfigHeader theme variation and come in order (Power-ups, Effects,
## Channel Extras) with each toggle under its own section (the two Power-up
## toggles in one two-column grid, the four Effects toggles in another); every
## toggle shows the setting's default (Power-ups off, Effects on); clicking one
## writes its RS.settings key (and back), and nothing resizes the window.
## settings_interactions_defaults: a settings.tres from before these keys (with
## kevin_channel_extras = true) loads the Power-up toggles off and the Effects
## toggles on, nothing migrated, and a save keeps them.
func _test_config_interactions_sections() -> void:
	_begin()
	const NAME := "config_interactions_sections"
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	var fresh := RSSettings.new()
	var bad: PackedStringArray = []
	var size0: Vector2i = wc.size
	var vb: VBoxContainer = wc.vb_interactions
	# Captions: text, theme variation, order.
	var headers := {
		wc.lb_interactions_power_ups: RSWinConfig.INTERACTIONS_POWER_UPS_TITLE,
		wc.lb_interactions_effects: RSWinConfig.INTERACTIONS_EFFECTS_TITLE,
		wc.lb_interactions_channel_extras: RSWinConfig.INTERACTIONS_CHANNEL_EXTRAS_TITLE,
	}
	for lb: Variant in headers:
		if lb == null or not (lb is Label):
			bad.append("caption missing")
			continue
		var l := lb as Label
		if l.text != headers[lb] or l.theme_type_variation != &"RSConfigHeader" or l.get_parent() != vb:
			bad.append("caption '%s' variation=%s parent=%s" % [l.text, l.theme_type_variation, l.get_parent()])
	if RSWinConfig.INTERACTIONS_POWER_UPS_TITLE != "Power-ups" or RSWinConfig.INTERACTIONS_EFFECTS_TITLE != "Effects" \
			or RSWinConfig.INTERACTIONS_CHANNEL_EXTRAS_TITLE != "Channel Extras":
		bad.append("caption titles")
	var order: Array = [wc.lb_interactions_power_ups, wc.ck_turn_stream_off_power_up, wc.lb_turn_stream_off_note,
		wc.gc_interactions_power_ups, wc.lb_interactions_effects, wc.gc_interactions_effects,
		wc.lb_interactions_channel_extras, wc.ck_kevin_channel_extras]
	var last: int = -1
	for n: Variant in order:
		var idx: int = (n as Node).get_index() if n is Node and (n as Node).get_parent() == vb else -1
		if idx <= last:
			bad.append("order: %s at %d after %d" % [(n as Node).name if n is Node else "null", idx, last])
		last = idx
	var groups := {
		wc.gc_interactions_power_ups: [wc.ck_mullion_beanz_power_up, wc.ck_jumpscare],
		wc.gc_interactions_effects: [wc.ck_beans_effect, wc.ck_grenades_effect, wc.ck_fart_effect, wc.ck_cheer_effect],
	}
	for gc: Variant in groups:
		if gc == null or (gc as GridContainer).columns != 2:
			bad.append("grid missing or not two columns")
			continue
		for ck: Variant in groups[gc]:
			if ck == null or (ck as Node).get_parent() != gc:
				bad.append("%s not in %s" % [(ck as Node).name if ck != null else "null", (gc as Node).name])
	# Defaults shown and toggles bound to their keys.
	var toggles: Dictionary = wc.interactions_toggles()
	var keys_ok: bool = toggles.size() == 6
	for key: StringName in INTERACTIONS_POWER_UP_KEYS + INTERACTIONS_EFFECT_KEYS:
		keys_ok = keys_ok and toggles.has(key)
	if not keys_ok:
		bad.append("toggle keys %s" % [toggles.keys()])
	var defaults_ok := true
	for key: StringName in INTERACTIONS_POWER_UP_KEYS:
		defaults_ok = defaults_ok and fresh.get(key) == false
	for key: StringName in INTERACTIONS_EFFECT_KEYS:
		defaults_ok = defaults_ok and fresh.get(key) == true
	if not defaults_ok:
		bad.append("RSSettings defaults (Power-ups off, Effects on) wrong")
	var shown_ok := true
	var bound_ok := true
	var tab0: int = wc.current_tab_index()
	wc.select_tab(RSWinConfig.TAB_INTERACTIONS)
	await _physics_frames(2)
	for key: StringName in toggles:
		var ck: CheckButton = toggles[key]
		if ck == null:
			bound_ok = false
			continue
		var v0: bool = s.get(key) == true
		shown_ok = shown_ok and ck.button_pressed == v0 and v0 == (fresh.get(key) == true)
		ck.button_pressed = not v0
		var flipped: bool = s.get(key) == (not v0)
		ck.button_pressed = v0
		bound_ok = bound_ok and flipped and s.get(key) == v0
	if not shown_ok:
		bad.append("a toggle doesn't show its default")
	if not bound_ok:
		bad.append("a toggle doesn't write its setting")
	var tab_fits: bool = wc.tab_page_needed_height(RSWinConfig.TAB_INTERACTIONS) \
		<= (wc.tabs.get_tab_control(RSWinConfig.TAB_INTERACTIONS) as Control).size.y + 0.5
	if not tab_fits:
		bad.append("Interactions tab needs %.1f px, page %.1f" % [wc.tab_page_needed_height(RSWinConfig.TAB_INTERACTIONS),
			(wc.tabs.get_tab_control(RSWinConfig.TAB_INTERACTIONS) as Control).size.y])
	if wc.size != size0:
		bad.append("window %s -> %s" % [size0, wc.size])
	wc.select_tab(tab0)
	await _physics_frames(2)
	RS._flush_settings_save()
	_report(NAME, bad.is_empty(), "size=%s problems=%s" % [wc.size, bad])


func _test_settings_interactions_defaults() -> void:
	_begin()
	const NAME := "settings_interactions_defaults"
	var path := ProjectSettings.globalize_path("user://smoke_interactions_defaults.tres")
	var resaved_path := ProjectSettings.globalize_path("user://smoke_interactions_defaults_resaved.tres")
	if not (_in_smoke_dir(path) and _in_smoke_dir(resaved_path)):
		_report(NAME, false, "temp path not in the smoke data dir: %s" % path)
		return
	var text := '[gd_resource type="Resource" script_class="RSSettings" format=3]\n\n' \
		+ '[ext_resource type="Script" uid="uid://dnej81t16ud80" path="res://classes/RSSettings.gd" id="1_rsset"]\n\n' \
		+ '[resource]\nscript = ExtResource("1_rsset")\nkevin_channel_extras = true\nchat_notifications_enabled = false\n'
	_write_test_file(path, text)
	var old: RSSettings = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var check := func(r: RSSettings) -> bool:
		if r == null or r.kevin_channel_extras != true or r.chat_notifications_enabled != false:
			return false
		for key: StringName in INTERACTIONS_POWER_UP_KEYS:
			if r.get(key) != false:
				return false
		for key: StringName in INTERACTIONS_EFFECT_KEYS:
			if r.get(key) != true:
				return false
		return true
	var loaded_ok: bool = check.call(old) and old.migrated_keys.is_empty()
	var resaved_ok := false
	if old != null and ResourceSaver.save(old, resaved_path) == OK:
		var again: RSSettings = ResourceLoader.load(resaved_path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
		resaved_ok = check.call(again)
	old = null
	_remove_test_file(path)
	_remove_test_file(resaved_path)
	var cleaned: bool = not FileAccess.file_exists(path) and not FileAccess.file_exists(resaved_path)
	_report(NAME, loaded_ok and resaved_ok and cleaned,
		"old_file_power_ups_off_effects_on_extras_kept=%s resaved=%s cleaned=%s" % [loaded_ok, resaved_ok, cleaned])


## Each of the six Interactions toggles blocks its triggers while off and lets
## them through while on (overlay started; thanks banners off). Paid and reward
## entries are probed (their Entry.run swapped for a counter, restored after),
## so the real dispatch and gate checks run without the heavy effects; the
## Jumpscare toggle is also checked with the REAL scare, both for the
## "jumpscare" Power-up and for the jumpscare_woman Extension SKU; the chat
## commands (!b, !fart) run for real. Reports, one per toggle:
## - interactions_toggle_mullion_beanz: the "A mullion beanz" Power-up; gate
##   mullion_beanz_power_up_enabled (not KEVIN): runs with the extras OFF and
##   the toggle on, refused with the extras ON and the toggle off.
## - interactions_toggle_jumpscare: the "jumpscare" Power-up AND the
##   jumpscare_woman SKU, both on gate jumpscare_enabled (not KEVIN): with the
##   toggle off neither scares (extras ON), with it on both do (extras OFF).
## - interactions_toggle_beans: the "beans" reward, the beans / test_beans SKUs
##   and "!b 2".
## - interactions_toggle_grenades: the "Granades!" reward and the grenades SKU.
## - interactions_toggle_fart: the "fart" reward and "!fart".
## - interactions_toggle_cheer: the Cheer! reward (title cheer_reward_title()).
func _test_interactions_toggles() -> void:
	await _settle()
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var saved := {}
	for key: StringName in INTERACTIONS_POWER_UP_KEYS + INTERACTIONS_EFFECT_KEYS + [&"kevin_channel_extras", &"thanks_enabled"]:
		saved[key] = s.get(key)
	s.thanks_enabled = false
	var ids := [0]
	var next_id := func() -> String:
		ids[0] += 1
		return "smoke-interactions-%d-%d" % [ids[0], randi()]
	# Probe: swap an entry's run callable for a counter.
	var hits := {}
	var originals := {}
	var probe := func(e: RSEffects.Entry, tag: String) -> void:
		hits[tag] = 0
		originals[tag] = [e, e.run]
		e.run = func(_u, _d) -> void: hits[tag] += 1
	var unprobe := func() -> void:
		for tag: String in originals:
			var pair: Array = originals[tag]
			(pair[0] as RSEffects.Entry).run = pair[1]
		originals.clear()
	var pu_body := func(title: String) -> Dictionary:
		return {"power_up_id": "smoke", "power_up_title": title, "bits": 1, "user_login": SMOKE_USER}
	var sku_body := func(sku: String) -> Dictionary:
		return {"product_sku": sku, "bits": 1, "user_login": SMOKE_USER}
	var reward := func(title: String) -> void:
		_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body(title))
	# A reward goes through a user lookup (await) first: give it time to reach
	# the gate (the smoke user is known, so it is quick).
	var after_reward := func() -> void:
		await _wait(0.5)

	# --- A mullion beanz ---
	_begin()
	var mb_e: RSEffects.Entry = c.power_up_effects.find(RSCustom.MULLION_BEANZ_POWER_UP)
	var mb_gate: bool = mb_e != null and mb_e.gate == RSCustom.GATE_MULLION_BEANZ_POWER_UP \
		and c.power_up_effects.gate_for("A mullion beanz") != RSEffects.GATE_KEVIN
	var mb_off := false
	var mb_on := false
	if mb_e != null:
		probe.call(mb_e, "mullion")
		s.kevin_channel_extras = true
		s.mullion_beanz_power_up_enabled = false
		_relay_frame("power_up", pu_body.call("A mullion beanz"), "", next_id.call())
		await _physics_frames(3)
		mb_off = hits["mullion"] == 0
		s.kevin_channel_extras = false
		s.mullion_beanz_power_up_enabled = true
		_relay_frame("power_up", pu_body.call("A mullion beanz"), "", next_id.call())
		await _physics_frames(3)
		mb_on = hits["mullion"] == 1
		unprobe.call()
	_report("interactions_toggle_mullion_beanz", mb_gate and mb_off and mb_on,
		"own_gate_not_kevin=%s off_with_extras_on_refused=%s on_with_extras_off_runs=%s" % [mb_gate, mb_off, mb_on])

	# --- Jumpscare: the Power-up AND the jumpscare_woman SKU ---
	_begin()
	var q: RSEffects.Queue = c.jumpscare_queue
	var js_pu_e: RSEffects.Entry = c.power_up_effects.find(RSCustom.JUMPSCARE_POWER_UP)
	var js_sku_e: RSEffects.Entry = c.extension_effects.find("jumpscare_woman")
	var js_gate: bool = js_pu_e != null and js_sku_e != null and js_pu_e.gate == RSCustom.GATE_JUMPSCARE \
		and js_sku_e.gate == RSCustom.GATE_JUMPSCARE and c.power_up_effects.gate_for("jumpscare") != RSEffects.GATE_KEVIN
	var js_idle: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 5.0)
	c.jumpscare_seconds_override = 0.2
	# Off (extras ON must not open it): neither the Power-up nor the SKU scares.
	s.kevin_channel_extras = true
	s.jumpscare_enabled = false
	var runs0: int = q.runs
	_relay_frame("power_up", pu_body.call("jumpscare"), "", next_id.call())
	var pu_shown_off: bool = await _until(_jumpscare_visible, 0.5)
	var pu_off: bool = not pu_shown_off and q.runs == runs0
	_relay_frame("extension", sku_body.call("jumpscare_woman"), "", next_id.call())
	var sku_shown_off: bool = await _until(_jumpscare_visible, 0.5)
	var sku_off: bool = not sku_shown_off and q.runs == runs0
	# On (extras OFF): each one scares, for real, through the paid queue.
	s.kevin_channel_extras = false
	s.jumpscare_enabled = true
	_relay_frame("power_up", pu_body.call("jumpscare"), "", next_id.call())
	var pu_shown: bool = await _until(_jumpscare_visible, 1.5)
	var pu_on: bool = pu_shown and q.runs == runs0 + 1
	await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 3.0)
	_relay_frame("extension", sku_body.call("jumpscare_woman"), "", next_id.call())
	var sku_shown: bool = await _until(_jumpscare_visible, 1.5)
	var sku_on: bool = sku_shown and q.runs == runs0 + 2
	await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 3.0)
	c.jumpscare_seconds_override = 0.0
	_report("interactions_toggle_jumpscare", js_gate and js_idle and pu_off and sku_off and pu_on and sku_on,
		"one_gate_not_kevin=%s idle=%s off: power_up_refused=%s jumpscare_woman_refused=%s on: power_up_scares=%s jumpscare_woman_scares=%s runs +%d" % [
		js_gate, js_idle, pu_off, sku_off, pu_on, sku_on, q.runs - runs0])
	s.kevin_channel_extras = saved[&"kevin_channel_extras"]

	# --- Beans: reward, beans / test_beans SKUs, !b ---
	_begin()
	var beans_entries := {"reward": c.reward_effects.find("beans"), "sku_beans": c.extension_effects.find("beans"),
		"sku_test_beans": c.extension_effects.find("test_beans")}
	var beans_gate := true
	for k: String in beans_entries:
		var e: RSEffects.Entry = beans_entries[k]
		beans_gate = beans_gate and e != null and e.gate == RSCustom.GATE_BEANS
	var beans_off := false
	var beans_on := false
	var cmd_off := false
	var cmd_on := false
	if beans_gate:
		for k: String in beans_entries:
			probe.call(beans_entries[k], k)
		var fire_beans := func() -> void:
			reward.call("beans")
			_relay_frame("extension", sku_body.call("beans"), "", next_id.call())
			_relay_frame("extension", sku_body.call("test_beans"), "", next_id.call())
			await after_reward.call()
		s.beans_effect_enabled = false
		await fire_beans.call()
		beans_off = hits["reward"] == 0 and hits["sku_beans"] == 0 and hits["sku_test_beans"] == 0
		s.beans_effect_enabled = true
		await fire_beans.call()
		beans_on = hits["reward"] == 1 and hits["sku_beans"] == 1 and hits["sku_test_beans"] == 1
		unprobe.call()
		# !b 2, for real.
		await _settle()
		var refused0: int = c.effect_toggle_refused
		var b0 := _bodies()
		s.beans_effect_enabled = false
		c.chat_beans("", null, PackedStringArray(["2"]))
		await _physics_frames(10)
		cmd_off = _bodies() == b0 and c.effect_toggle_refused == refused0 + 1
		s.beans_effect_enabled = true
		c.chat_beans("", null, PackedStringArray(["2"]))
		var spawned: bool = await _until(func(): return _bodies() >= b0 + 2, 2.0)
		cmd_on = spawned and c.effect_toggle_refused == refused0 + 1
	_report("interactions_toggle_beans", beans_gate and beans_off and beans_on and cmd_off and cmd_on,
		"gates=%s off: reward_skus_refused=%s b_refused=%s on: reward_skus_run=%s b_spawns=%s" % [
		beans_gate, beans_off, cmd_off, beans_on, cmd_on])

	# --- Grenades: reward, grenades SKU ---
	_begin()
	var gr_reward: RSEffects.Entry = c.reward_effects.find("Granades!")
	var gr_sku: RSEffects.Entry = c.extension_effects.find("grenades")
	var gr_gate: bool = gr_reward != null and gr_sku != null and gr_reward.gate == RSCustom.GATE_GRENADES \
		and gr_sku.gate == RSCustom.GATE_GRENADES
	var gr_off := false
	var gr_on := false
	if gr_gate:
		probe.call(gr_reward, "gr_reward")
		probe.call(gr_sku, "gr_sku")
		s.grenades_effect_enabled = false
		reward.call("Granades!")
		_relay_frame("extension", sku_body.call("grenades"), "", next_id.call())
		await after_reward.call()
		gr_off = hits["gr_reward"] == 0 and hits["gr_sku"] == 0
		s.grenades_effect_enabled = true
		reward.call("Granades!")
		_relay_frame("extension", sku_body.call("grenades"), "", next_id.call())
		await after_reward.call()
		gr_on = hits["gr_reward"] == 1 and hits["gr_sku"] == 1
		unprobe.call()
	_report("interactions_toggle_grenades", gr_gate and gr_off and gr_on,
		"gates=%s off_refused=%s on_runs=%s" % [gr_gate, gr_off, gr_on])

	# --- Fart: reward, !fart ---
	_begin()
	var fart_e: RSEffects.Entry = c.reward_effects.find("fart")
	var fart_gate: bool = fart_e != null and fart_e.gate == RSCustom.GATE_FART
	var fart_off := false
	var fart_on := false
	var fcmd_off := false
	var fcmd_on := false
	if fart_gate:
		probe.call(fart_e, "fart")
		s.fart_effect_enabled = false
		reward.call("fart")
		await after_reward.call()
		fart_off = hits["fart"] == 0
		s.fart_effect_enabled = true
		reward.call("fart")
		await after_reward.call()
		fart_on = hits["fart"] == 1
		unprobe.call()
		# !fart, for real.
		var custom_sfx: AudioStreamPlayer = c.get_node("sfx_custom")
		custom_sfx.stop()
		var refused1: int = c.effect_toggle_refused
		s.fart_effect_enabled = false
		c.chat_fart()
		await _physics_frames(3)
		fcmd_off = not custom_sfx.playing and c.effect_toggle_refused == refused1 + 1
		s.fart_effect_enabled = true
		c.chat_fart()
		var played: bool = await _until(func(): return custom_sfx.playing and custom_sfx.stream != null, 1.0)
		fcmd_on = played and c.effect_toggle_refused == refused1 + 1
		custom_sfx.stop()
	_report("interactions_toggle_fart", fart_gate and fart_off and fart_on and fcmd_off and fcmd_on,
		"gate=%s off: reward_refused=%s fart_cmd_refused=%s on: reward_runs=%s fart_cmd_plays=%s" % [
		fart_gate, fart_off, fcmd_off, fart_on, fcmd_on])

	# --- Cheer: the Cheer! reward ---
	_begin()
	var cheer_e: RSEffects.Entry = c._cheer_effect
	var cheer_gate: bool = cheer_e != null and cheer_e.gate == RSCustom.GATE_CHEER
	var cheer_off := false
	var cheer_on := false
	if cheer_gate:
		probe.call(cheer_e, "cheer")
		s.cheer_effect_enabled = false
		reward.call(c.cheer_reward_title())
		await after_reward.call()
		cheer_off = hits["cheer"] == 0
		s.cheer_effect_enabled = true
		reward.call(c.cheer_reward_title())
		await after_reward.call()
		cheer_on = hits["cheer"] == 1
		unprobe.call()
	_report("interactions_toggle_cheer", cheer_gate and cheer_off and cheer_on,
		"gate=%s off_refused=%s on_runs=%s" % [cheer_gate, cheer_off, cheer_on])

	for key: StringName in saved:
		s.set(key, saved[key])
	await _settle()


## True if on-stream text talks about paying for Bits (never allowed on stream:
## no buy / spend / purchase / donate, any form).
static func _has_paid_verb(text: String) -> bool:
	var t := text.to_lower()
	for w: String in ["buy", "bought", "spend", "spent", "purchas", "donat"]:
		if t.contains(w):
			return true
	return false


## M4 Task 1: the public Twitch Extension Bits catalog
## (RSCustom.GENERIC_EXTENSION_SKUS) works with kevin_channel_extras OFF (the
## default), while Kevin's channel-specific triggers stay gated. Reports:
## - extension_catalog_generic: every catalog SKU has a paid entry in
##   extension_effects gated by its Interactions toggle
##   (RSCustom.GENERIC_EXTENSION_SKU_GATES: beans / grenades / jumpscare, never
##   GATE_KEVIN) with no cooldown / age limit, its
##   label from the catalog, clean on-stream text (label and banner without
##   buy/spend/purchase/donate) and a suggested price of 30-50 Bits;
##   jumpscare_woman runs through RSCustom.jumpscare_queue with the abort hook;
##   any SKU outside the catalog is gated by GATE_KEVIN; the table's default
##   gate is NONE.
## - extension_sku_extras_off: with the extras off (and the Jumpscare toggle
##   on; Beans and Grenades are on by default), beans and test_beans spawn
##   bodies, grenades spawns grenades, and two jumpscare_woman purchases (two
##   ids) both play, one after the other, through jumpscare_queue. Each run
##   credits exactly one "A viewer unleashed <label>!" banner (RSThanks), none
##   naming Bits or a paying verb. A duplicate relay event id (beans, and a
##   jumpscare) runs nothing and credits nothing (paid_seen, paid_duplicates).
## - kevin_extras_gated_skus: with the extras off, Kevin's channel-point titles
##   keep gate KEVIN; the "jumpscare" and "A mullion beanz" Power-ups are behind
##   their own toggles (not KEVIN) and, with those off (the default), do
##   nothing (no scare, no banner); Turn Stream Off has no Extension SKU
##   (no key mentions it, and SKU events named after it start no countdown and
##   credit nothing).
func _test_extension_catalog_extras_off() -> void:
	await _settle()
	_begin()
	var c: RSCustom = RS.custom
	var t: RSThanks = RS.thanks
	var x: RSEffects = c.extension_effects
	var q: RSEffects.Queue = c.jumpscare_queue
	var saved := _thanks_save()
	var extras_default_off: bool = RS.settings.kevin_channel_extras == false
	RS.settings.kevin_channel_extras = false
	RS.settings.thanks_enabled = true
	# jumpscare_woman is behind the Jumpscare toggle (default off): on for the
	# catalog run, off again for kevin_extras_gated_skus below.
	var js_toggle_default_off: bool = RS.settings.jumpscare_enabled == false
	RS.settings.jumpscare_enabled = true
	t.seconds_override = 0.1
	var thanks_idle_before: bool = await _thanks_idle()

	# --- extension_catalog_generic ---
	var problems: PackedStringArray = []
	if x.default_gate != RSEffects.GATE_NONE:
		problems.append("default_gate=%s" % x.default_gate)
	for sku: String in RSCustom.GENERIC_EXTENSION_SKUS:
		var row: Array = RSCustom.GENERIC_EXTENSION_SKUS[sku]
		var e: RSEffects.Entry = x.find(sku)
		if e == null:
			problems.append("%s: no entry" % sku)
			continue
		var want_gate: StringName = RSCustom.GENERIC_EXTENSION_SKU_GATES.get(sku, &"?")
		if e.gate != want_gate or e.gate == RSEffects.GATE_KEVIN or not RSEffects.gate_open(x.gate_for(sku)):
			problems.append("%s: gated by %s (want %s)" % [sku, e.gate, want_gate])
		if not e.paid or e.cooldown_s != 0.0 or e.max_age_s != 0.0 or e.vetted:
			problems.append("%s: paid=%s cooldown=%.1f max_age=%.1f vetted=%s" % [sku, e.paid, e.cooldown_s, e.max_age_s, e.vetted])
		var banner: String = RSThanks.banner_text(RSThanks.KIND_EXTENSION, "", e.label)
		if e.label != str(row[0]) or e.label.is_empty() or _has_paid_verb(e.label) or _has_paid_verb(banner) \
				or banner != "%s unleashed %s!" % [RSThanks.NO_NAME, e.label]:
			problems.append("%s: label '%s' banner '%s'" % [sku, e.label, banner])
		var bits: int = int(row[1])
		if bits < 30 or bits > 50:
			problems.append("%s: suggested %d Bits" % [sku, bits])
	var js_e: RSEffects.Entry = x.find("jumpscare_woman")
	if js_e == null or js_e.queue != q or not js_e.abort.is_valid():
		problems.append("jumpscare_woman: not on jumpscare_queue with its abort hook")
	for key: String in x.keys():
		if not RSCustom.GENERIC_EXTENSION_SKUS.has(key) and x.gate_for(key) != RSEffects.GATE_KEVIN:
			problems.append("%s: outside the catalog but not gated KEVIN" % key)
	if RSCustom.GENERIC_EXTENSION_SKU_GATES.keys() != RSCustom.GENERIC_EXTENSION_SKUS.keys():
		problems.append("SKU gate table keys %s" % [RSCustom.GENERIC_EXTENSION_SKU_GATES.keys()])
	_report("extension_catalog_generic", extras_default_off and js_toggle_default_off and problems.is_empty(),
		"extras_default_off=%s jumpscare_toggle_default_off=%s skus=%s problems=%s" % [extras_default_off, js_toggle_default_off,
		RSCustom.GENERIC_EXTENSION_SKUS.keys(), problems])

	# --- extension_sku_extras_off ---
	_begin()
	var seen: Array[String] = []
	var grab := func(text: String) -> void: seen.append(text)
	t.banner_shown.connect(grab)
	var dup0: int = c.paid_duplicates
	var n0: int = t.credited
	var steps: PackedStringArray = []
	var body := func(sku: String) -> Dictionary:
		return {"product_sku": sku, "bits": int(RSCustom.GENERIC_EXTENSION_SKUS[sku][1]), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}

	# beans: 69 fake beans, then the same id again does nothing.
	var b0 := _bodies()
	_relay_frame("extension", body.call("beans"), "", "smoke-catalog-beans")
	var beans_ran: bool = await _until(func(): return _bodies() >= b0 + 10, 4.0)
	var beans_ok: bool = beans_ran and t.credited - n0 == 1
	await _settle()
	var b1 := _bodies()
	_relay_frame("extension", body.call("beans"), "", "smoke-catalog-beans")
	await _physics_frames(10)
	var beans_dup: bool = c.paid_duplicates - dup0 == 1 and t.credited - n0 == 1 and _bodies() <= b1
	steps.append("beans=%s beans_dup_skipped=%s" % [beans_ok, beans_dup])

	# test_beans: the existing in-development product, same effect.
	var b2 := _bodies()
	_relay_frame("extension", body.call("test_beans"), "", "smoke-catalog-test-beans")
	var test_beans_ran: bool = await _until(func(): return _bodies() >= b2 + 10, 4.0)
	var test_beans_ok: bool = test_beans_ran and t.credited - n0 == 2
	await _settle()
	steps.append("test_beans=%s" % test_beans_ok)

	# grenades: a handful (the physics scene caps live grenades at MAX_GRANADES).
	var g0: int = RS.physic_scene.current_granades.size()
	var g_want: int = mini(g0 + RSCustom.EXTENSION_GRENADES, RS.physic_scene.MAX_GRANADES)
	_relay_frame("extension", body.call("grenades"), "", "smoke-catalog-grenades")
	var grenades_ran: bool = await _until(func(): return RS.physic_scene.current_granades.size() >= g_want, 2.0)
	var grenades_ok: bool = grenades_ran and t.credited - n0 == 3
	steps.append("grenades=%s(%d -> %d)" % [grenades_ok, g0, RS.physic_scene.current_granades.size()])

	# jumpscare_woman twice (two ids) plus a duplicate of the first: two scares,
	# in turn, through the paid jumpscare queue; the duplicate is skipped.
	var js_idle: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 5.0)
	c.jumpscare_seconds_override = 0.2
	var runs0: int = q.runs
	_relay_frame("extension", body.call("jumpscare_woman"), "", "smoke-catalog-js-1")
	_relay_frame("extension", body.call("jumpscare_woman"), "", "smoke-catalog-js-2")
	_relay_frame("extension", body.call("jumpscare_woman"), "", "smoke-catalog-js-1")
	var queued_behind: bool = q.waiting_count() == 1 or q.runs - runs0 >= 1
	var tl: Dictionary = await _jumpscare_timeline(q, 5.0)
	c.jumpscare_seconds_override = 0.0
	var js_ok: bool = js_idle and queued_behind and q.runs - runs0 == 2 and int(tl["shows"]) == 2 and bool(tl["alternating"]) \
		and c.paid_duplicates - dup0 == 2 and t.credited - n0 == 5
	steps.append("jumpscare_queue=%s(runs +%d shows %d alternating %s)" % [js_ok, q.runs - runs0, tl["shows"], tl["alternating"]])

	var thanks_idle_after: bool = await _thanks_idle()
	t.banner_shown.disconnect(grab)
	var want: Array[String] = ["A viewer unleashed beans!", "A viewer unleashed beans!", "A viewer unleashed grenades!",
		"A viewer unleashed a jumpscare!", "A viewer unleashed a jumpscare!"]
	var texts_ok: bool = seen == want
	var clean := true
	for s: String in seen:
		if _has_paid_verb(s) or s.to_lower().contains("bits") or s.contains("30") or s.contains("40") or s.contains("50"):
			clean = false
	_report("extension_sku_extras_off", thanks_idle_before and beans_ok and beans_dup and test_beans_ok and grenades_ok \
			and js_ok and texts_ok and clean and thanks_idle_after,
		"%s texts=%s clean_on_stream=%s duplicates=+%d thanks_idle=%s/%s" % [" ".join(steps), seen, clean,
		c.paid_duplicates - dup0, thanks_idle_before, thanks_idle_after])

	# --- kevin_extras_gated_skus ---
	_begin()
	RS.settings.jumpscare_enabled = false
	var gate_problems: PackedStringArray = []
	if c.power_up_effects.default_gate != RSEffects.GATE_KEVIN or c.kevin_reward_effects.default_gate != RSEffects.GATE_KEVIN:
		gate_problems.append("default gates power_up=%s kevin_reward=%s" % [c.power_up_effects.default_gate, c.kevin_reward_effects.default_gate])
	# Own toggles (default off), not KEVIN.
	var pu_gates := {"jumpscare": RSCustom.GATE_JUMPSCARE, "A mullion beanz": RSCustom.GATE_MULLION_BEANZ_POWER_UP}
	for title: String in pu_gates:
		if c.power_up_effects.gate_for(title) != pu_gates[title] or RSEffects.gate_open(c.power_up_effects.gate_for(title)):
			gate_problems.append("power-up '%s' gate %s (want %s, closed)" % [title, c.power_up_effects.gate_for(title), pu_gates[title]])
	for title: String in ["Beer Nye!", "smoke chirp", "open browser history", "Impersonate iRadDev"]:
		if c.kevin_reward_effects.gate_for(title) != RSEffects.GATE_KEVIN or RSEffects.gate_open(c.kevin_reward_effects.gate_for(title)):
			gate_problems.append("reward '%s' open" % title)
	var n1: int = t.credited
	var runs1: int = q.runs
	_relay_frame("power_up", {"power_up_id": "smoke", "power_up_title": "jumpscare", "bits": 1, "user_login": SMOKE_USER}, "", "smoke-catalog-pu-js")
	_relay_frame("power_up", {"power_up_id": "smoke", "power_up_title": "A mullion beanz", "bits": 1, "user_login": SMOKE_USER}, "", "smoke-catalog-pu-mullion")
	await _physics_frames(10)
	var pu_silent: bool = t.credited == n1 and q.runs == runs1 and not _jumpscare_visible() and not RS.custom.jumpscare_sfx.playing
	# Turn Stream Off: Power-up only, never an Extension SKU.
	var tso_no_key := true
	for key: String in x.keys():
		var k := key.to_lower()
		if k.contains("stream") or k.contains("turn") or k.contains("shut"):
			tso_no_key = false
	var tso0: int = c.turn_stream_off_started
	for sku: String in ["turn_stream_off", RSCustom.TURN_STREAM_OFF_POWER_UP, "Shut down stream"]:
		if x.find(sku) != null:
			tso_no_key = false
		_relay_frame("extension", {"product_sku": sku, "bits": 50, "user_login": SMOKE_USER}, "", "smoke-catalog-tso-%s" % sku.to_lower().replace(" ", "-"))
	await _physics_frames(5)
	var tso_silent: bool = c.turn_stream_off_started == tso0 and t.credited == n1
	_thanks_restore(saved)
	_report("kevin_extras_gated_skus", gate_problems.is_empty() and pu_silent and tso_no_key and tso_silent,
		"gates=%s power_ups_silent=%s turn_stream_off_no_extension_sku=%s turn_stream_off_sku_events_silent=%s" % [
		gate_problems, pu_silent, tso_no_key, tso_silent])


func _test_menu_beans() -> void:
	await _settle()
	_begin()
	var before := _bodies()
	RS.btn_floating_menu._on_btn_beans_pressed()
	var ok: bool = await _until(func(): return _bodies() > before, 3.0)
	await _physics_frames(10)
	_report("menu_beans", ok, "bodies %d -> %d" % [before, _bodies()])


func _test_reward_beans() -> void:
	_begin()
	var before := _bodies()
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("beans"))
	var ok: bool = await _until(func(): return _bodies() > before, 3.0)
	_report("reward_beans", ok, "EventSub channel points 'beans': bodies %d -> %d" % [before, _bodies()])


func _test_fake_beans() -> void:
	await _settle()
	_begin()
	var before := _bodies()
	RS.custom.spawn_fake_beans("", null, PackedStringArray(["5"])) # chat !b 5
	var ok: bool = await _until(func(): return _bodies() >= before + 5, 3.0)
	_report("cmd_fake_beans", ok, "!b 5: bodies %d -> %d" % [before, _bodies()])


## Live cheer layers (RSCustom.cheer): group RSCustom.CHEER_GROUP, not queued
## for deletion.
func _cheer_layers() -> Array[Node]:
	var out: Array[Node] = []
	for n in get_tree().get_nodes_in_group(RSCustom.CHEER_GROUP):
		if not n.is_queued_for_deletion():
			out.append(n)
	return out


## Generic "Cheer!" reward (runs with kevin_channel_extras off). One redemption
## must start one run: a CanvasLayer below the jumpscare with five textured
## sprites and the applause playing. A second redemption while it runs is
## queued, a third is dropped, the queued run starts only after the first is
## gone (never two layers at once), and everything is freed at the end. Runs are
## shortened with RSCustom.cheer_seconds_override so the check stays quick; the
## real lifetime (applause length, ~5.04 s) is checked separately.
func _test_reward_cheer() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var title_ok: bool = RSCustom.CHEER_REWARD_TITLE == "Cheer!" and c.cheer_reward_title() == "Cheer!"
	var audio_s: float = c.cheer_audio_seconds()
	var length_ok: bool = absf(audio_s - 5.04) < 0.25
	var plays_before: int = c.cheer_plays
	var dropped_before: int = c.cheer_dropped
	c.cheer_seconds_override = 1.0

	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Cheer!"))
	var started: bool = await _until(func(): return c.cheer_plays == plays_before + 1 and _cheer_layers().size() == 1, 2.0)
	var layer: CanvasLayer = _cheer_layers()[0] as CanvasLayer if started else null
	var sprites: int = 0
	var layer_ok := false
	var sfx_ok := false
	if layer:
		for s in layer.find_children("*", "Sprite2D", true, false):
			if (s as Sprite2D).texture != null:
				sprites += 1
		layer_ok = layer.layer == RSCustom.CHEER_LAYER and layer.layer < 128 and not layer.is_in_group("UI")
		var p: AudioStreamPlayer = layer.get_node_or_null("sfx_cheer") as AudioStreamPlayer
		sfx_ok = p != null and p.stream != null and p.playing

	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Cheer!"))
	var queued: bool = await _until(func(): return c.is_cheer_queued(), 1.0)
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Cheer!"))
	var dropped: bool = await _until(func(): return c.cheer_dropped == dropped_before + 1, 1.0)
	var not_stacked: bool = _cheer_layers().size() == 1 and c.cheer_plays == plays_before + 1

	var max_layers := [0]
	var second_started := func() -> bool:
		max_layers[0] = maxi(max_layers[0], _cheer_layers().size())
		return c.cheer_plays == plays_before + 2
	var all_done := func() -> bool:
		max_layers[0] = maxi(max_layers[0], _cheer_layers().size())
		return not c.is_cheer_running() and _cheer_layers().is_empty()
	var run_s: float = c.cheer_seconds_override + RSCustom.CHEER_DROP + RSCustom.CHEER_STAGGER + 2.0
	var second: bool = await _until(second_started, run_s)
	var finished: bool = await _until(all_done, run_s)
	c.cheer_seconds_override = 0.0
	var total_runs: int = c.cheer_plays - plays_before

	var ok: bool = title_ok and length_ok and started and sprites == 5 and layer_ok and sfx_ok \
		and queued and dropped and not_stacked and second and finished and max_layers[0] <= 1 and total_runs == 2
	_report("reward_cheer", ok, "title_default=%s applause=%.2fs started=%s sprites=%d layer_ok=%s sfx_playing=%s queued=%s third_dropped=%s not_stacked=%s queued_ran=%s freed=%s max_layers=%d runs=%d" % [
		title_ok, audio_s, started, sprites, layer_ok, sfx_ok, queued, dropped, not_stacked, second, finished, max_layers[0], total_runs])


## Live water layers (RSHydration), not queued for deletion.
func _water_layers() -> Array[Node]:
	var out: Array[Node] = []
	for n in get_tree().get_nodes_in_group(RSHydration.HYDRATION_GROUP):
		if not n.is_queued_for_deletion():
			out.append(n)
	return out


## "Hydration Check" reward over EventSub, extras off, runs shortened with
## RSHydration.seconds_scale. The first redemption shows one full-screen shader
## rect below every alert layer that takes no mouse input (the collector RSMain
## fills the "UI" group with finds nothing in it). Two more redemptions wait, a
## fourth is dropped. The shader's level only rises to 1, holds there, then only
## falls. All three runs play one at a time and leave nothing behind. Nodes and
## shader parameters only: headless compiles no shader and draws no pixels.
func _test_reward_hydration() -> void:
	_begin()
	const TYPE := "channel.channel_points_custom_reward_redemption.add"
	var h: RSHydration = RS.hydration
	var q: RSEffects.Queue = h.queue
	var e: RSEffects.Entry = RS.custom.reward_effects.find("Hydration Check")
	var wired: bool = e != null and e.queue == q and e.gate == RSEffects.GATE_NONE and not e.paid \
		and e.abort.is_valid() and q.watchdog_s > h.run_s()
	var runs0: int = h.runs
	var finished0: int = h.finished_runs
	var dropped0: int = q.dropped
	var clean_before: bool = _water_layers().is_empty() and h.level == 0.0 and not q.is_busy()
	h.seconds_scale = 0.2

	_eventsub(TYPE, _reward_body("Hydration Check"))
	var started: bool = await _until(func(): return h.runs == runs0 + 1 and _water_layers().size() == 1, 2.0)
	var layer: CanvasLayer = _water_layers()[0] as CanvasLayer if started else null
	var rect: ColorRect = layer.get_node_or_null("water") as ColorRect if layer else null
	var mat: ShaderMaterial = rect.material as ShaderMaterial if rect else null
	var look_ok := false
	var click_through := false
	if mat:
		var vp: Vector2 = get_viewport().get_visible_rect().size
		look_ok = layer.layer == RSHydration.HYDRATION_LAYER and layer.layer < RSGoalUnlock.SPEED_LINES_LAYER \
			and layer.layer < RSGoalBar.GOAL_LAYER and layer.layer < RSCustom.EVENT_ALERT_LAYER \
			and mat.shader != null and mat.shader.resource_path == RSHydration.SHADER \
			and rect.size.is_equal_approx(vp) \
			and is_equal_approx(float(mat.get_shader_parameter("aspect")), vp.x / vp.y)
		click_through = rect.mouse_filter == Control.MOUSE_FILTER_IGNORE and not rect.is_in_group("UI") \
			and not layer.is_in_group("UI") and RS.get_all_control_nodes(layer).is_empty()

	for i: int in 3:
		_eventsub(TYPE, _reward_body("Hydration Check"))
	var queued: bool = await _until(func(): return q.waiting_count() == 2 and q.dropped == dropped0 + 1, 1.0)
	var not_stacked: bool = _water_layers().size() == 1 and h.runs == runs0 + 1

	# Every frame of the first run: the level the shader was given.
	var levels: Array[float] = []
	var sample_first := func() -> bool:
		if h.finished_runs > finished0:
			return true
		if mat != null:
			levels.append(float(mat.get_shader_parameter("level")))
		return false
	var first_over: bool = await _until(sample_first, h.run_s() + 2.0)
	var top: int = levels.find(1.0)
	var held: int = levels.count(1.0)
	var rises: bool = top > 0 and levels[0] < 0.5
	var drains: bool = top >= 0 and levels.back() < 0.5
	for i: int in range(1, levels.size()):
		if i <= top and levels[i] < levels[i - 1]:
			rises = false
		elif i > top and levels[i] > levels[i - 1]:
			drains = false

	var max_layers := [0]
	var queue_done := func() -> bool:
		max_layers[0] = maxi(max_layers[0], _water_layers().size())
		return not q.is_busy()
	var all_done: bool = await _until(queue_done, 3.0 * (h.run_s() + RSHydration.QUEUE_GAP_S) + 2.0)
	var cleaned: bool = all_done and _water_layers().is_empty() and not h.is_showing() and h.level == 0.0 \
		and h.runs == runs0 + 3 and h.finished_runs == finished0 + 3 and max_layers[0] == 1
	h.seconds_scale = 1.0

	_report("reward_hydration", wired and clean_before and started and look_ok and click_through and queued \
			and not_stacked and first_over and rises and held >= 2 and drains and cleaned,
		"wired=%s clean_before=%s started=%s look_ok=%s click_through=%s two_wait_fourth_dropped=%s not_stacked=%s first_over=%s rises=%s frames_full=%d drains=%s cleaned=%s runs=%d finished=%d max_layers=%d" % [
		wired, clean_before, started, look_ok, click_through, queued, not_stacked, first_over, rises, held, drains,
		cleaned, h.runs - runs0, h.finished_runs - finished0, max_layers[0]])


## RSHydration.stop_now (the queue's abort hook) in the middle of a run removes
## the water at once, the stopped run does nothing more when its timer ends (not
## counted as finished), and the next redemption plays normally.
func _test_hydration_stop() -> void:
	_begin()
	const TYPE := "channel.channel_points_custom_reward_redemption.add"
	var h: RSHydration = RS.hydration
	var q: RSEffects.Queue = h.queue
	h.seconds_scale = 0.1
	var finished0: int = h.finished_runs
	_eventsub(TYPE, _reward_body("Hydration Check"))
	var rising: bool = await _until(func(): return h.level > 0.1, 2.0)
	h.stop_now()
	var gone: bool = _water_layers().is_empty() and not h.is_showing() and h.level == 0.0
	var idle: bool = await _until(func(): return not q.is_busy(), h.run_s() + 2.0)
	var stayed_gone: bool = _water_layers().is_empty() and h.level == 0.0 and h.finished_runs == finished0
	_eventsub(TYPE, _reward_body("Hydration Check"))
	var next_ok: bool = await _until(func(): return h.finished_runs == finished0 + 1 and not q.is_busy(),
		h.run_s() + RSHydration.QUEUE_GAP_S + 2.0)
	next_ok = next_ok and _water_layers().is_empty()
	h.seconds_scale = 1.0
	_report("hydration_stop", rising and gone and idle and stayed_gone and next_ok,
		"rising=%s gone_at_once=%s queue_idle=%s stayed_gone=%s next_run_plays=%s" % [rising, gone, idle, stayed_gone, next_ok])


func _test_relay_extension_beans() -> void:
	_begin()
	var before := _bodies()
	var seq := _relay_frame("extension", {"product_sku": "test_beans", "bits": 1, "user_login": SMOKE_USER})
	# 69 beans, one every 0.03 s -- just check they are flowing.
	var ok: bool = await _until(func(): return _bodies() >= before + 10, 4.0)
	_report("relay_extension_test_beans", ok and RS.nivek_relay._last_seq == seq,
		"bodies %d -> %d, relay cursor=%d (sent %d)" % [before, _bodies(), RS.nivek_relay._last_seq, seq])


func _test_relay_cursor() -> void:
	_begin()
	RS.nivek_relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())
	var ready_ok: bool = RS.nivek_relay.is_ready()
	_relay_frame("redemption", {"user_login": SMOKE_USER}) # relay isn't the redemption source here: nothing runs, the cursor advances
	var seq := _relay_frame("command", {"action": "beans", "args": ["3"], "user_login": SMOKE_USER}) # legacy kind: same
	var f := FileAccess.open(RSNivekRelay._CURSOR_PATH, FileAccess.READ)
	var persisted := f.get_as_text().strip_edges() if f else "<missing>"
	_report("relay_ready_and_cursor", ready_ok and persisted == str(seq),
		"ready=%s cursor_file=%s expected=%d" % [ready_ok, persisted, seq])


## Paid relay events (power_up, extension) carrying the same envelope id run
## once (RSCustom.paid_seen, paid_duplicates); without an id they are never
## deduped; the same id string under the other kind is not a duplicate. Runs are
## counted with a probe entry added to the real tables for this check (removed
## afterwards): bean counts drift and the jumpscare guard would hide a second
## run. The real test_beans SKU is then sent twice with one id.
func _test_paid_dedupe() -> void:
	await _settle()
	_begin()
	var c: RSCustom = RS.custom
	var relay: RSNivekRelay = RS.nivek_relay
	const PROBE := "smoke_paid_probe"
	var runs := {"power_up": 0, "extension": 0}
	c.power_up_effects.add(PROBE, func(_u, _d): runs["power_up"] += 1)
	c.extension_effects.add(PROBE, func(_u, _d): runs["extension"] += 1)
	var got: Array[RSTwitchEventData] = []
	var grab := func(d: RSTwitchEventData) -> void: got.append(d)
	relay.power_up_redeemed.connect(grab)
	var pu := {"power_up_id": "smoke", "power_up_title": PROBE, "bits": 1, "user_login": SMOKE_USER}
	var ext := {"product_sku": PROBE, "bits": 1, "user_login": SMOKE_USER}
	var dup_before: int = c.paid_duplicates

	# Same id twice per kind: one run each. The extension reuses the power-up's
	# id string, which must not count as a duplicate across kinds.
	var first_seq := _relay_frame("power_up", pu, "", "smoke-paid-1")
	_relay_frame("power_up", pu, "", "smoke-paid-1")
	_relay_frame("extension", ext, "", "smoke-paid-1")
	_relay_frame("extension", ext, "", "smoke-paid-1")
	var same_id_once: bool = runs["power_up"] == 1 and runs["extension"] == 1 and c.paid_duplicates - dup_before == 2
	var ids_ok: bool = got.size() == 2 and got[0].relay_event_id == "smoke-paid-1" and got[0].relay_seq == first_seq
	# No id: never deduped, both run.
	_relay_frame("power_up", pu)
	_relay_frame("power_up", pu)
	_relay_frame("extension", ext)
	_relay_frame("extension", ext)
	var no_id_runs: bool = runs["power_up"] == 3 and runs["extension"] == 3 and c.paid_duplicates - dup_before == 2
	relay.power_up_redeemed.disconnect(grab)
	c.power_up_effects._entries.erase(PROBE)
	c.extension_effects._entries.erase(PROBE)

	# The real test_beans SKU twice with one id: the second is a duplicate. Both
	# frames still advance the cursor.
	var before := _bodies()
	var beans := {"product_sku": "test_beans", "bits": 1, "user_login": SMOKE_USER}
	_relay_frame("extension", beans, "", "smoke-paid-beans")
	var seq := _relay_frame("extension", beans, "", "smoke-paid-beans")
	var beans_dup: bool = c.paid_duplicates - dup_before == 3
	var flowing: bool = await _until(func(): return _bodies() >= before + 10, 4.0)
	var cursor_ok: bool = relay._last_seq == seq
	var bounded: bool = c.paid_seen.size() <= RSEffects.PAID_SEEN_CAP

	_report("paid_dedupe", same_id_once and ids_ok and no_id_runs and beans_dup and flowing and cursor_ok and bounded,
		"same_id_once=%s id_on_data=%s no_id_runs_twice=%s runs=%s duplicates=%d test_beans_dup=%s beans_flowing=%s cursor=%s seen=%d (cap %d)" % [
		same_id_once, ids_ok, no_id_runs, runs, c.paid_duplicates - dup_before, beans_dup, flowing, cursor_ok,
		c.paid_seen.size(), RSEffects.PAID_SEEN_CAP])


## An event frame whose seq is at or below the relay cursor was already handled:
## it is skipped (no emit, cursor and cursor file unchanged,
## RSNivekRelay.events_skipped + 1). A higher seq is delivered and advances the
## cursor; a frame without seq is delivered and leaves it alone. With no cursor
## (0, a fresh relay like a first connect) nothing is skipped; that fresh relay
## shares the cursor file, which is restored afterwards.
func _test_relay_cursor_skip() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	# Unmapped title: delivered frames only log "Unmapped power-up".
	var probe := {"power_up_id": "smoke", "power_up_title": "smoke_cursor_probe", "bits": 1, "user_login": SMOKE_USER}
	var emits := [0]
	var count := func(_d: RSTwitchEventData) -> void: emits[0] += 1
	relay.power_up_redeemed.connect(count)

	var cursor := _relay_frame("power_up", probe)
	var delivered: bool = emits[0] == 1 and relay._last_seq == cursor
	var skipped_before: int = relay.events_skipped
	_relay_frame("power_up", probe, "", "", cursor) # same seq again
	_relay_frame("power_up", probe, "", "", cursor - 5) # older
	var skipped: bool = emits[0] == 1 and relay.events_skipped - skipped_before == 2 \
		and relay._last_seq == cursor and _slots_cursor_file() == str(cursor)
	var next := _relay_frame("power_up", probe)
	var newer: bool = emits[0] == 2 and relay._last_seq == next and _slots_cursor_file() == str(next)
	# No seq (0): never skipped, cursor untouched.
	relay._on_message(JSON.stringify({"type": "event", "event": {"kind": "power_up", "data": probe}}).to_utf8_buffer())
	var no_seq: bool = emits[0] == 3 and relay._last_seq == next and relay.events_skipped - skipped_before == 2
	relay.power_up_redeemed.disconnect(count)

	# Cursor 0: a fresh relay (not in the tree, not connected to RSCustom).
	var fresh := RSNivekRelay.new()
	fresh._ready_seen = true
	var fresh_emits := [0]
	fresh.power_up_redeemed.connect(func(_d: RSTwitchEventData) -> void: fresh_emits[0] += 1)
	var low := {"type": "event", "event": {"seq": 3, "kind": "power_up", "data": probe}}
	fresh._on_message(JSON.stringify(low).to_utf8_buffer())
	var zero_ok: bool = fresh_emits[0] == 1 and fresh.events_skipped == 0 and fresh._last_seq == 3
	fresh.free()
	relay._persist_cursor() # the fresh relay wrote "3" to the shared cursor file
	var restored: bool = _slots_cursor_file() == str(relay._last_seq)

	_report("relay_cursor_skip", delivered and skipped and newer and no_seq and zero_ok and restored,
		"delivered=%s at_or_below_skipped=%s (skips %d) newer_delivered=%s no_seq_delivered=%s cursor0_delivers=%s file_restored=%s cursor=%d" % [
		delivered, skipped, relay.events_skipped - skipped_before, newer, no_seq, zero_ok, restored, relay._last_seq])


## The saved cursor is ahead of the server's seq (DB restore, other nivek). The
## relay is offline in smoke, so a reconnect is simulated with
## _reset_connection_state (what _on_open does before the hello).
##   A: cursor 500, ready, live power-up (new id) 6, cheer 7, extension 8: all
##      delivered, cursor_resets + 1 (the warning is logged in that same branch),
##      cursor and file 8. Re-sending 8 and 7 on that connection: skipped.
##   B: reconnect, replay 7 and 8 before ready (at or below the cursor 8):
##      skipped (Kevin's decision), no reset; ready, live 9: delivered.
##   C: reconnect: the per-connection high-water (9) is cleared, so after ready a
##      live 4 is treated as a server behind us (reset + delivered), not as a
##      re-sent frame.
##   D: cursor 500, reconnect, ready, live seq 500 (equal to the cursor):
##      delivered, cursor_resets + 1, cursor and file stay 500.
## Cursor, file and connection state are restored afterwards. The existing
## emits / resets / skips fields report A-C; D has its own field at the end.
func _test_relay_cursor_ahead() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var saved_cursor: int = relay._last_seq
	var saved_conn: int = relay._conn_seq
	var saved_ready: bool = relay._ready_seen
	var saved_ts: float = relay._newest_ts
	var skipped_before: int = relay.events_skipped
	var resets_before: int = relay.cursor_resets
	var emits := {"power_up": 0, "cheer": 0, "extension": 0}
	var on_pu := func(_d: RSTwitchEventData) -> void: emits["power_up"] += 1
	var on_cheer := func(_d: RSTwitchEventData) -> void: emits["cheer"] += 1
	var on_ext := func(_d: RSTwitchEventData) -> void: emits["extension"] += 1
	relay.power_up_redeemed.connect(on_pu)
	relay.cheered.connect(on_cheer)
	relay.extension_interaction.connect(on_ext)
	# Unmapped title / SKU and an anonymous cheer: delivered frames only log.
	var pu := {"power_up_id": "smoke", "power_up_title": "smoke_cursor_probe", "bits": 1, "user_login": SMOKE_USER}
	var ext := {"product_sku": "smoke_cursor_probe", "bits": 1, "user_login": SMOKE_USER}
	var cheer := {"user_login": SMOKE_USER, "user_name": "RsoSmokeUser", "is_anonymous": true, "bits": 100, "message": "smoke"}
	var ready_frame := JSON.stringify({"type": "ready"}).to_utf8_buffer()

	# A: cursor ahead of the server.
	relay._last_seq = 500
	relay._persist_cursor()
	relay._reset_connection_state()
	relay._on_message(ready_frame)
	_relay_frame("power_up", pu, "", "smoke-ahead-pu-6", 6)
	_relay_frame("cheer", cheer, "", "smoke-ahead-cheer-7", 7)
	_relay_frame("extension", ext, "", "smoke-ahead-ext-8", 8)
	var live_delivered: bool = emits["power_up"] == 1 and emits["cheer"] == 1 and emits["extension"] == 1
	var reset_once: bool = relay.cursor_resets - resets_before == 1
	var cursor_a: bool = relay._last_seq == 8 and _slots_cursor_file() == "8"
	_relay_frame("extension", ext, "", "smoke-ahead-ext-8", 8) # re-sent on this connection
	_relay_frame("cheer", cheer, "", "smoke-ahead-cheer-7", 7)
	var resent_skipped: bool = emits["cheer"] == 1 and emits["extension"] == 1 \
		and relay.events_skipped - skipped_before == 2 and relay._last_seq == 8

	# B: reconnect, replay at or below the cursor before ready.
	relay._reset_connection_state()
	var conn_reset: bool = relay._conn_seq == 0 and not relay._ready_seen
	_relay_frame("power_up", pu, "", "", 7)
	_relay_frame("power_up", pu, "", "", 8)
	var replay_skipped: bool = emits["power_up"] == 1 and relay.events_skipped - skipped_before == 4 \
		and relay.cursor_resets - resets_before == 1 and relay._last_seq == 8
	relay._on_message(ready_frame)
	_relay_frame("power_up", pu, "", "", 9)
	var live_after: bool = emits["power_up"] == 2 and relay._last_seq == 9 and _slots_cursor_file() == "9"

	# C: reconnect clears the per-connection high-water (9).
	relay._reset_connection_state()
	relay._on_message(ready_frame)
	_relay_frame("power_up", pu, "", "", 4)
	var high_water_reset: bool = emits["power_up"] == 3 and relay.cursor_resets - resets_before == 2 \
		and relay._last_seq == 4 and relay.events_skipped - skipped_before == 4

	# The existing output fields report A-C, as before D was added.
	var emits_abc: Dictionary = emits.duplicate()
	var resets_abc: int = relay.cursor_resets - resets_before
	var skips_abc: int = relay.events_skipped - skipped_before

	# D: a live seq exactly equal to the cursor (500) after ready: the server is
	# behind (it re-issued our last seq), so delivered with a reset; the cursor
	# stays 500.
	relay._last_seq = 500
	relay._persist_cursor()
	relay._reset_connection_state()
	relay._on_message(ready_frame)
	_relay_frame("power_up", pu, "", "", 500)
	var live_equal: bool = emits["power_up"] == 4 and relay.cursor_resets - resets_before == 3 \
		and relay._last_seq == 500 and _slots_cursor_file() == "500" \
		and relay.events_skipped - skipped_before == 4

	relay.power_up_redeemed.disconnect(on_pu)
	relay.cheered.disconnect(on_cheer)
	relay.extension_interaction.disconnect(on_ext)
	relay._last_seq = saved_cursor
	relay._persist_cursor()
	relay._conn_seq = saved_conn
	relay._ready_seen = saved_ready
	relay._newest_ts = saved_ts
	var restored: bool = _slots_cursor_file() == str(saved_cursor)

	_report("relay_cursor_ahead", live_delivered and reset_once and cursor_a and resent_skipped and conn_reset \
		and replay_skipped and live_after and high_water_reset and restored and live_equal,
		"live_below_cursor_delivered=%s emits=%s resets=%d cursor_reset_to_8=%s resent_skipped=%s conn_reset=%s pre_ready_replay_skipped=%s live_after_replay=%s high_water_cleared=%s skips=%d file_restored=%s live_equal_cursor_delivered=%s" % [
		live_delivered, emits_abc, resets_abc, cursor_a, resent_skipped, conn_reset,
		replay_skipped, live_after, high_water_reset, skips_abc, restored, live_equal])


func _write_test_file(path: String, text: String) -> void:
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f:
		f.store_string(text)
		f.close()


func _remove_test_file(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


func _read_test_file(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	return f.get_as_text() if f else "<missing>"


## RSNivekRelay.read_cursor_file / write_cursor_file with temp paths in the
## throwaway data dir (the real cursor file is not touched until the last step).
## Reads: main valid + partial tmp (no newline) -> main; main missing / empty /
## garbage + complete tmp -> tmp; main valid + complete larger tmp -> tmp; main
## valid + complete smaller tmp -> main; both missing -> 0. Writes: the file ends
## up holding "<seq>\n" with no tmp left behind, a second write over the existing
## file works (the path that needs remove-then-rename on Windows), and a write
## over a leftover partial tmp works. Last, a relay loading the real cursor next
## to a leftover complete tmp (same value) resumes from it and folds the tmp away.
func _test_relay_cursor_tmp() -> void:
	_begin()
	var main_p: String = "user://smoke_cursor_test.txt"
	var tmp_p: String = "user://smoke_cursor_test.txt.tmp"
	var cases: Array[String] = []
	var check := func(label: String, main_text: Variant, tmp_text: Variant, want: int) -> void:
		_remove_test_file(main_p)
		_remove_test_file(tmp_p)
		if main_text != null:
			_write_test_file(main_p, str(main_text))
		if tmp_text != null:
			_write_test_file(tmp_p, str(tmp_text))
		var got := RSNivekRelay.read_cursor_file(main_p, tmp_p)
		if got != want:
			cases.append("%s=%d(want %d)" % [label, got, want])
	check.call("main_tmp_partial", "12", "99", 12)
	check.call("main_missing", null, "15\n", 15)
	check.call("main_empty", "", "15\n", 15)
	check.call("main_garbage", "x7", "15\n", 15)
	check.call("tmp_larger", "12\n", "20\n", 20)
	check.call("tmp_smaller", "30", "20\n", 30)
	check.call("both_missing", null, null, 0)
	check.call("tmp_partial_only", null, "15", 0)
	var reads_ok: bool = cases.is_empty()

	_remove_test_file(main_p)
	_remove_test_file(tmp_p)
	var first: bool = RSNivekRelay.write_cursor_file(main_p, tmp_p, 41) == OK \
		and _read_test_file(main_p) == "41\n" and not FileAccess.file_exists(tmp_p)
	var second: bool = RSNivekRelay.write_cursor_file(main_p, tmp_p, 42) == OK \
		and _read_test_file(main_p) == "42\n" and not FileAccess.file_exists(tmp_p) \
		and RSNivekRelay.read_cursor_file(main_p, tmp_p) == 42
	_write_test_file(tmp_p, "9") # interrupted earlier write
	var over_partial: bool = RSNivekRelay.write_cursor_file(main_p, tmp_p, 43) == OK \
		and _read_test_file(main_p) == "43\n" and not FileAccess.file_exists(tmp_p)
	_remove_test_file(main_p)
	_remove_test_file(tmp_p)

	# Real paths: persisting leaves no tmp; a leftover complete tmp is folded in.
	var relay: RSNivekRelay = RS.nivek_relay
	relay._persist_cursor()
	var real_clean: bool = _read_test_file(RSNivekRelay._CURSOR_PATH) == str(relay._last_seq) + "\n" \
		and not FileAccess.file_exists(RSNivekRelay._CURSOR_TMP_PATH)
	_write_test_file(RSNivekRelay._CURSOR_TMP_PATH, str(relay._last_seq) + "\n")
	var fresh := RSNivekRelay.new()
	var loaded: int = fresh._load_cursor()
	fresh.free()
	var tidied: bool = loaded == relay._last_seq and not FileAccess.file_exists(RSNivekRelay._CURSOR_TMP_PATH) \
		and _slots_cursor_file() == str(relay._last_seq)

	_report("relay_cursor_tmp", reads_ok and first and second and over_partial and real_clean and tidied,
		"read_fallbacks=%s first_write=%s rewrite_existing=%s write_over_partial_tmp=%s real_no_tmp=%s load_folds_tmp=%s (cursor %d)" % [
		"ok" if reads_ok else ",".join(cases), first, second, over_partial, real_clean, tidied, relay._last_seq])


## Relay cheers carrying the same envelope id (the EventSub message id) run
## RSCustom.on_cheered once (cheer_seen key "cheer:<id>", paid_duplicates + 1);
## cheers without an id (like the direct Twitch path) are never deduped; a
## power-up with the same id string does not collide with the cheer. In smoke the
## relay is not the cheer source, so on_cheered is bound to relay.cheered for
## this check only. Runs = cheered emits minus duplicates skipped. Anonymous
## cheers, so a run only logs. Then cheers have their own seen-set
## (RSCustom.cheer_seen): a power-up id recorded before 300 distinct cheer ids
## (fed to on_cheered directly) is still in paid_seen and still a duplicate,
## paid_seen doesn't grow, and cheer_seen holds exactly PAID_SEEN_CAP, its oldest
## evicted. The existing fields report the first part.
func _test_paid_dedupe_cheer() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var relay: RSNivekRelay = RS.nivek_relay
	var was_bound: bool = relay.cheered.is_connected(c.on_cheered)
	if not was_bound:
		relay.cheered.connect(c.on_cheered)
	var got: Array[RSTwitchEventData] = []
	var grab := func(d: RSTwitchEventData) -> void: got.append(d)
	relay.cheered.connect(grab)
	var cheer := {"user_login": SMOKE_USER, "user_name": "RsoSmokeUser", "is_anonymous": true, "bits": 100, "message": "smoke"}
	var pu := {"power_up_id": "smoke", "power_up_title": "smoke_cursor_probe", "bits": 1, "user_login": SMOKE_USER}
	var dup_before: int = c.paid_duplicates

	var first_seq := _relay_frame("cheer", cheer, "", "smoke-cheer-1")
	_relay_frame("cheer", cheer, "", "smoke-cheer-1")
	var same_id_once: bool = got.size() == 2 and c.paid_duplicates - dup_before == 1
	var ids_ok: bool = got.size() >= 1 and got[0].relay_event_id == "smoke-cheer-1" and got[0].relay_seq == first_seq
	_relay_frame("cheer", cheer)
	_relay_frame("cheer", cheer)
	var no_id_twice: bool = got.size() == 4 and c.paid_duplicates - dup_before == 1
	# Power-up first, then a cheer with the same id string: not a duplicate.
	_relay_frame("power_up", pu, "", "smoke-cheer-shared")
	_relay_frame("cheer", cheer, "", "smoke-cheer-shared")
	var no_collision: bool = got.size() == 5 and c.paid_duplicates - dup_before == 1

	relay.cheered.disconnect(grab)
	if not was_bound:
		relay.cheered.disconnect(c.on_cheered)
	var dup_main: int = c.paid_duplicates - dup_before
	var runs: int = got.size() - dup_main

	# Own seen-set: a power-up id recorded before 300 distinct cheer ids is still
	# a duplicate afterwards, while cheer_seen evicts its oldest at its cap. The
	# cheers are fed to on_cheered directly (anonymous: they only log).
	var cap: int = RSEffects.PAID_SEEN_CAP
	var evict_pu_id := "smoke-cheer-evict-pu"
	_relay_frame("power_up", pu, "", evict_pu_id)
	var paid_size0: int = c.paid_seen.size()
	var dup_evict0: int = c.paid_duplicates
	var cheer_n: int = 300
	for i in cheer_n:
		var cd := RSTwitchEventData.new()
		cd.username = SMOKE_USER
		cd.is_anonymous = true
		cd.bits = 100
		cd.relay_event_id = "smoke-cheer-cap-%d" % i
		c.on_cheered(cd)
	var cheers_separate: bool = c.cheer_seen.cap == cap and c.cheer_seen.size() == cap \
		and c.paid_seen.size() == paid_size0 and c.paid_seen.has("power_up:" + evict_pu_id) \
		and not c.paid_seen.has("cheer:smoke-cheer-cap-0") and c.paid_duplicates == dup_evict0
	var cheer_evicted: bool = not c.cheer_seen.has("cheer:smoke-cheer-cap-0") \
		and not c.cheer_seen.has("cheer:smoke-cheer-cap-%d" % (cheer_n - cap - 1)) \
		and c.cheer_seen.has("cheer:smoke-cheer-cap-%d" % (cheer_n - cap)) \
		and c.cheer_seen.has("cheer:smoke-cheer-cap-%d" % (cheer_n - 1))
	# The power-up is still remembered: re-sending it is a duplicate.
	_relay_frame("power_up", pu, "", evict_pu_id)
	var pu_still_dup: bool = c.paid_duplicates - dup_evict0 == 1
	var dup_evict: int = c.paid_duplicates - dup_evict0

	_report("paid_dedupe_cheer", same_id_once and ids_ok and no_id_twice and no_collision and runs == 4 \
		and cheers_separate and cheer_evicted and pu_still_dup,
		"same_id_once=%s id_on_data=%s no_id_runs_twice=%s no_cross_kind_collision=%s emits=%d duplicates=%d runs=%d cheer_set_separate=%s cheer_set_evicts_oldest=%s (size %d, cap %d) power_up_still_dup_after_%d_cheers=%s (dups %d)" % [
		same_id_once, ids_ok, no_id_twice, no_collision, got.size(), dup_main, runs,
		cheers_separate, cheer_evicted, c.cheer_seen.size(), cap, cheer_n, pu_still_dup, dup_evict])


# ------------------------- slot machine widget --------------------------------
# All slots checks feed relay frames through RSNivekRelay._on_message (no
# network), like relay_ready_and_cursor. The cursor file lives in the throwaway
# data dir. Each check waits until no slots layer is left before it reports.

## Live slots layers: group RSCustom.SLOTS_GROUP, not queued for deletion.
func _slots_layers() -> Array[Node]:
	var out: Array[Node] = []
	for n in get_tree().get_nodes_in_group(RSCustom.SLOTS_GROUP):
		if not n.is_queued_for_deletion():
			out.append(n)
	return out


## RFC 3339 UTC timestamp `offset_s` seconds from now, e.g. "2026-12-05T20:15:00Z".
func _slots_time(offset_s: int = 0) -> String:
	return Time.get_datetime_string_from_unix_time(int(Time.get_unix_time_from_system()) + offset_s, false) + "Z"


## A payload shaped like nivek's (PR #287) with a new spin_id and, unless given,
## a fresh created_at.
func _slots_body(result: String, symbols: Array, created_at: String = "") -> Dictionary:
	_slots_n += 1
	return {
		"spin_id": "smoke-spin-%d" % _slots_n,
		"user_id": str(SMOKE_USER_ID),
		"user_login": SMOKE_USER,
		"user_name": "RsoSmokeUser",
		"result": result,
		"symbols": symbols,
		"bet": 10,
		"payout": 200 if result == "win" else 0,
		"new_balance": 500,
		"unit_name": "coins",
		"created_at": created_at if not created_at.is_empty() else _slots_time(),
	}


## Waits until no slots run is playing or queued and no slots layer is left.
func _slots_idle(timeout_s: float = 8.0) -> bool:
	var c: RSCustom = RS.custom
	return await _until(func(): return not c.is_slots_running() and not c.is_slots_queued() and _slots_layers().is_empty(), timeout_s)


func _slots_cursor_file() -> String:
	var f := FileAccess.open(RSNivekRelay._CURSOR_PATH, FileAccess.READ)
	return f.get_as_text().strip_edges() if f else "<missing>"


## Slots sounds currently playing, across every slots layer (including one
## that is queued for deletion).
func _slots_playing_sfx() -> int:
	var n: int = 0
	for layer in get_tree().get_nodes_in_group(RSCustom.SLOTS_GROUP):
		for p in layer.find_children("*", "AudioStreamPlayer", false, false):
			if (p as AudioStreamPlayer).playing:
				n += 1
	return n


## RSCustom.slots_layout at fit 1 (1080p, 1440p, 4K) and at smaller sizes that
## shrink the widget: panel and win back-light both inside the viewport, and at
## 1080p fit is exactly 1 with the panel (480x216) at the expected inset
## (144, 64.8). Pure maths, so it covers sizes the headless window can't have.
func _slots_layout_on_screen() -> bool:
	var sizes: Array[Vector2] = [Vector2(1920, 1080), Vector2(2560, 1440), Vector2(3840, 2160),
		Vector2(1280, 720), Vector2(640, 360), Vector2(300, 150), Vector2(150, 400)]
	for vp in sizes:
		var lay := RSCustom.slots_layout(vp)
		var screen := Rect2(Vector2.ZERO, vp).grow(0.01)
		var panel: Rect2 = lay["panel"]
		var glow: Rect2 = lay["glow"]
		if not screen.encloses(panel) or not screen.encloses(glow) or not glow.encloses(panel):
			return false
	var hd := RSCustom.slots_layout(Vector2(1920, 1080))
	var hd_panel: Rect2 = hd["panel"]
	var hd_glow: Rect2 = hd["glow"]
	var hd_fit: float = hd["fit"]
	return is_equal_approx(hd_fit, 1.0) and hd_panel.size.distance_to(Vector2(480.0, 216.0)) < 0.01 \
		and absf(hd_panel.end.x - (1920.0 - 144.0)) < 0.01 and absf(hd_panel.position.y - 64.8) < 0.01 \
		and absf(hd_glow.end.x - 1920.0) < 0.01 and absf(hd_glow.position.y) < 0.01


## One win or one loss: a CanvasLayer in group rs_slots on RSCustom.SLOTS_LAYER
## (below the jumpscare), metas slots_result / slots_symbols (3) / slots_spin_id,
## every Control ignoring the mouse and none in "UI", the panel inside the
## viewport and anchored top-right at the glow-safe inset (RSCustom.slots_inset,
## (144, 64.8) at fit 1), the result text after the reels stop (a win shows the
## gross payout, as in nivek's chat: "+200 coins"), the layer freed at the end, and the
## relay cursor at the frame's seq.
## Size: the panel is the 2.4x base size (RSCustom.SLOTS_SCALE_UP) times the
## fit-to-viewport scale. Sound (counters only, no audio driver needed): one
## spin.ogg per run; win.ogg once on a win, never on a loss; both players at
## RSCustom.SLOTS_SFX_VOLUME_DB (40% amplitude, about -8 dB). A win also has a
## back-light "slots_glow" behind the panel, wholly inside the viewport (also
## checked from the layout maths at fit 1 and smaller sizes), and
## "slots_sparkles" (CPUParticles2D) emitting after the reveal; a loss has
## neither. Nothing is left afterwards.
func _test_slots_result(feature: String, result: String, symbols: Array) -> void:
	_begin()
	var c: RSCustom = RS.custom
	var win := result == "win"
	var idle_before: bool = await _slots_idle()
	c.slots_seconds_scale = SLOTS_TEST_SCALE
	var runs_before: int = c.slots_runs
	var spin_sfx_before: int = c.slots_spin_sfx_plays
	var win_sfx_before: int = c.slots_win_sfx_plays
	var body := _slots_body(result, symbols)
	var seq := _relay_frame("slots", body)
	var started: bool = await _until(func(): return c.slots_runs == runs_before + 1 and _slots_layers().size() == 1, 1.0)
	var layer: CanvasLayer = _slots_layers()[0] as CanvasLayer if started else null
	var meta_ok := false
	var layer_ok := false
	var click_ok := false
	var placed := false
	var text_ok := false
	var where := "-"
	var texts := "-"
	var size_ok := false
	var spin_audio_ok := false
	var vol_ok := false
	var fx_ok := false
	var fx := "-"
	if layer:
		var spin_p := layer.get_node_or_null("sfx_slots_spin") as AudioStreamPlayer
		# The stream must have loaded (local_res/slots/spin.ogg present); whether
		# it is audibly playing is not checked (headless dummy driver).
		spin_audio_ok = spin_p != null and spin_p.stream != null
		# 60% quieter: 40% amplitude, 20*log10(0.4) = -7.96 dB.
		vol_ok = absf(RSCustom.SLOTS_SFX_VOLUME_DB - linear_to_db(0.4)) < 0.01 \
			and spin_p != null and is_equal_approx(spin_p.volume_db, RSCustom.SLOTS_SFX_VOLUME_DB)
		var syms: Variant = layer.get_meta("slots_symbols", null)
		var sym_list: PackedStringArray = syms if syms is PackedStringArray else PackedStringArray()
		meta_ok = str(layer.get_meta("slots_result", "")) == result \
			and str(layer.get_meta("slots_spin_id", "")) == str(body["spin_id"]) \
			and sym_list.size() == 3 and Array(sym_list) == symbols
		layer_ok = layer.layer == RSCustom.SLOTS_LAYER and layer.layer < 128 and not layer.is_in_group("UI")
		click_ok = true
		for n in layer.find_children("*", "Control", true, false):
			var ctl := n as Control
			if ctl.mouse_filter != Control.MOUSE_FILTER_IGNORE or ctl.is_in_group("UI"):
				click_ok = false
		# Just past the reveal: slid in, reels stopped, result text set.
		await _wait((RSCustom.SLOTS_REVEAL + 0.15) * SLOTS_TEST_SCALE + 0.05)
		var root: Control = layer.get_node_or_null("Slots") as Control if is_instance_valid(layer) else null
		if root:
			var vp := get_viewport().get_visible_rect().size
			var r := Rect2(root.position, root.size * root.scale)
			# 2.4x base size (200x90, margin 24), then shrunk to fit the viewport.
			# The inset to the top/right edges is the margin or, where it reaches
			# further, the win back-light's overflow (1.6x the panel, centered):
			# (144, 64.8) at fit 1. Same inset on a loss, so the panel doesn't jump.
			var base := Vector2(200.0, 90.0) * 2.4
			var base_margin := 24.0 * 2.4
			var glow_over := base * (1.6 - 1.0) / 2.0
			var inset := Vector2(maxf(base_margin, glow_over.x), maxf(base_margin, glow_over.y))
			var fit := minf(1.0, minf(vp.x / (base.x + 2.0 * inset.x), vp.y / (base.y + 2.0 * inset.y)))
			placed = Rect2(Vector2.ZERO, vp).encloses(r) and absf(r.end.x - (vp.x - inset.x * fit)) < 1.0 \
				and absf(r.position.y - inset.y * fit) < 1.0
			where = "%s in %s" % [r, vp]
			size_ok = is_equal_approx(RSCustom.SLOTS_SCALE_UP, 2.4) \
				and RSCustom.SLOTS_SIZE.is_equal_approx(base) and is_equal_approx(RSCustom.SLOTS_MARGIN, base_margin) \
				and is_equal_approx(RSCustom.SLOTS_GLOW_SPREAD, 1.6) \
				and RSCustom.slots_inset().is_equal_approx(inset) \
				and inset.is_equal_approx(Vector2(144.0, 64.8)) \
				and root.size.is_equal_approx(base) and absf(root.scale.x - fit) < 0.001 \
				and r.size.distance_to(base * fit) < 0.5
			var lb_name := root.get_node_or_null("lb_slots_name") as Label
			var lb_amount := root.get_node_or_null("lb_slots_amount") as Label
			if lb_name and lb_amount:
				texts = "'%s'/'%s'" % [lb_name.text, lb_amount.text]
				if win:
					# Gross payout 200 (bet 10), matching nivek's chat win line.
					text_ok = lb_name.text == "RsoSmokeUser won!" and lb_amount.text == "+200 coins"
				else:
					text_ok = lb_name.text == "RsoSmokeUser" and lb_amount.text == "-10 coins"
			# Win effects, checked just past the reveal (still inside the flash).
			var glow := root.find_child("slots_glow", true, false) as TextureRect
			var sparkles := root.find_child("slots_sparkles", true, false) as CPUParticles2D
			if win:
				var glow_ok: bool = glow != null and glow.get_parent() == root and glow.show_behind_parent \
					and glow.texture != null and glow.mouse_filter == Control.MOUSE_FILTER_IGNORE \
					and glow.modulate.a > 0.0 and Rect2(glow.position, glow.size).encloses(Rect2(Vector2.ZERO, root.size))
				# The whole back-light is on screen (it used to clip at the top
				# and right): here at the headless size, and from the layout
				# maths at fit 1 (1080p, 4K) and at shrunk sizes.
				var glow_rect := Rect2()
				if glow:
					glow_rect = Rect2(root.position + glow.position * root.scale, glow.size * root.scale)
				var glow_on_screen: bool = glow != null and Rect2(Vector2.ZERO, vp).grow(0.01).encloses(glow_rect)
				var layout_ok := _slots_layout_on_screen()
				var sparkles_ok: bool = sparkles != null and sparkles.emitting and sparkles.amount > 0 \
					and sparkles.texture != null
				var win_p := layer.get_node_or_null("sfx_slots_win") as AudioStreamPlayer
				var win_audio_ok: bool = win_p != null and win_p.stream != null
				vol_ok = vol_ok and win_p != null and is_equal_approx(win_p.volume_db, RSCustom.SLOTS_SFX_VOLUME_DB)
				fx_ok = glow_ok and glow_on_screen and layout_ok and sparkles_ok and win_audio_ok
				fx = "glow=%s glow_on_screen=%s (%s) layout_fit1=%s sparkles=%s win_stream=%s" % [
					glow_ok, glow_on_screen, glow_rect, layout_ok, sparkles_ok, win_audio_ok]
			else:
				fx_ok = glow == null and sparkles == null and layer.get_node_or_null("sfx_slots_win") == null
				fx = "none_on_loss=%s" % fx_ok
	var run_s: float = c.slots_run_seconds(win) * SLOTS_TEST_SCALE + 2.0
	var freed: bool = await _slots_idle(run_s)
	c.slots_seconds_scale = 1.0
	# The freed layer takes the glow, the sparkles and the players with it.
	await get_tree().process_frame
	var leftovers: int = get_tree().get_nodes_in_group(RSCustom.SLOTS_GROUP).size() \
		+ get_tree().root.find_children("slots_glow", "", true, false).size() \
		+ get_tree().root.find_children("slots_sparkles", "", true, false).size() \
		+ get_tree().root.find_children("sfx_slots_*", "AudioStreamPlayer", true, false).size()
	var spin_sfx: int = c.slots_spin_sfx_plays - spin_sfx_before
	var win_sfx: int = c.slots_win_sfx_plays - win_sfx_before
	var sfx_ok: bool = spin_audio_ok and vol_ok and spin_sfx == 1 and win_sfx == (1 if win else 0)
	var cursor_ok: bool = RS.nivek_relay._last_seq == seq
	var ok: bool = idle_before and started and meta_ok and layer_ok and click_ok and placed and size_ok and text_ok \
		and sfx_ok and fx_ok and freed and leftovers == 0 and cursor_ok
	_report(feature, ok, "started=%s meta=%s layer_ok=%s click_through=%s top_right=%s (%s) size_2.4x=%s text=%s %s sfx=%s (spin %d, win %d, stream %s, volume_-8dB %s) fx=%s (%s) freed=%s leftovers=%d cursor=%s" % [
		started, meta_ok, layer_ok, click_ok, placed, where, size_ok, text_ok, texts, sfx_ok, spin_sfx, win_sfx,
		spin_audio_ok, vol_ok, fx_ok, fx, freed, leftovers, cursor_ok])


## Celebration tiers (RSSlots.slots_tier / SLOTS_TIERS): 7-7-7 is the jackpot,
## BAR-BAR-BAR a big win, any other three of a kind an ordinary win, and a mixed
## row never more than that. One real run per tier: metas, the banner text
## (none on an ordinary win; on screen otherwise), sparkles, coins (big win up)
## and the full-width coin rain (jackpot only) emitting after the reveal, the
## rainbow tint (jackpot only), one win jingle plus the tier's encores, still
## click-through, and nothing left afterwards. Each tier runs longer and throws
## more sparkles than the one below, every encore fits before the fade-out, and
## no tier flashes faster than an ordinary win.
func _test_slots_jackpot_tiers() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var s: RSSlots = RS.slots
	var idle_before: bool = await _slots_idle()
	var map_ok: bool = RSSlots.SLOTS_TIERS.size() == 3
	for sym: String in RSSlots.SLOTS_SYMBOLS:
		var want: int = {"bar": RSSlots.SLOTS_TIER_BIG, "seven": RSSlots.SLOTS_TIER_JACKPOT}.get(sym, RSSlots.SLOTS_TIER_WIN)
		map_ok = map_ok and RSSlots.slots_tier(PackedStringArray([sym, sym, sym])) == want
	map_ok = map_ok and RSSlots.slots_tier(PackedStringArray(["seven", "seven", "bar"])) == RSSlots.SLOTS_TIER_WIN \
		and RSSlots.slots_tier(PackedStringArray()) == RSSlots.SLOTS_TIER_WIN
	var bigger := true
	for t: int in RSSlots.SLOTS_TIERS.size():
		var look: Dictionary = RSSlots.SLOTS_TIERS[t]
		var visible_s: float = float(look["flash_s"]) + float(look["hold_s"])
		var win_len: float = s._slots_win_sfx.get_length() if s._slots_win_sfx else 0.0
		for encore: Array in look["encores"]:
			bigger = bigger and float(encore[0]) + win_len / float(encore[1]) <= visible_s
		if t > 0:
			var below: Dictionary = RSSlots.SLOTS_TIERS[t - 1]
			bigger = bigger and s.slots_run_seconds(true, t) > s.slots_run_seconds(true, t - 1) \
				and int(look["sparkles"]) > int(below["sparkles"]) and int(look["coins"]) > int(below["coins"]) \
				and look["encores"].size() > below["encores"].size() \
				and int(look["pulses"]) / float(look["flash_s"]) < 3.0
	var notes: PackedStringArray = []
	var runs_ok := true
	var cases := {"star": [RSSlots.SLOTS_TIER_WIN, ""], "bar": [RSSlots.SLOTS_TIER_BIG, "BIG WIN!"],
		"seven": [RSSlots.SLOTS_TIER_JACKPOT, "JACKPOT!"]}
	c.slots_seconds_scale = SLOTS_TEST_SCALE
	for sym: String in cases:
		var tier: int = cases[sym][0]
		var title: String = cases[sym][1]
		var look: Dictionary = RSSlots.SLOTS_TIERS[tier]
		var win_sfx0: int = s.slots_win_sfx_plays
		var encores0: int = s.slots_encore_sfx_plays
		_relay_frame("slots", _slots_body("win", [sym, sym, sym]))
		var layers := _slots_layers()
		var layer: CanvasLayer = layers[0] as CanvasLayer if layers.size() == 1 else null
		var meta_ok: bool = layer != null and int(layer.get_meta("slots_tier", -1)) == tier
		await _wait((RSSlots.SLOTS_REVEAL + 0.3) * SLOTS_TEST_SCALE + 0.05)
		var fx_ok := false
		var click_ok := false
		if is_instance_valid(layer):
			var root := layer.get_node_or_null("Slots") as Control
			var banner := root.get_node_or_null("lb_slots_jackpot") as Label
			var sparkles := root.get_node_or_null("slots_sparkles") as CPUParticles2D
			var coins := root.get_node_or_null("slots_coins") as CPUParticles2D
			var rain := layer.get_node_or_null("slots_coin_rain") as CPUParticles2D
			var glow := root.get_node_or_null("glow") as Control
			var vp := get_viewport().get_visible_rect().size
			var banner_ok: bool = banner == null
			if not title.is_empty():
				banner_ok = banner != null and banner.text == title and banner.modulate.a > 0.0 \
					and Rect2(Vector2.ZERO, vp).encloses(Rect2(root.position + banner.position * root.scale, banner.size * root.scale))
			var coins_ok: bool = (coins == null) if int(look["coins"]) == 0 else (coins != null and coins.emitting and coins.texture != null)
			var rain_ok: bool = (rain == null) if tier != RSSlots.SLOTS_TIER_JACKPOT \
				else (rain != null and rain.emitting and is_equal_approx(rain.emission_rect_extents.x * 2.0, vp.x))
			var sparkles_ok: bool = sparkles != null and sparkles.emitting and sparkles.amount == int(look["sparkles"])
			var tint_ok: bool = glow != null and (glow.self_modulate != Color.WHITE) == (tier == RSSlots.SLOTS_TIER_JACKPOT)
			fx_ok = banner_ok and coins_ok and rain_ok and sparkles_ok and tint_ok
			click_ok = true
			for n in layer.find_children("*", "Control", true, false):
				click_ok = click_ok and (n as Control).mouse_filter == Control.MOUSE_FILTER_IGNORE and not n.is_in_group("UI")
			if not fx_ok:
				notes.append("%s fx: banner=%s coins=%s rain=%s sparkles=%s tint=%s" % [sym, banner_ok, coins_ok, rain_ok, sparkles_ok, tint_ok])
		var freed: bool = await _slots_idle(s.slots_run_seconds(true, tier) * SLOTS_TEST_SCALE + 2.0)
		await get_tree().process_frame
		var leftovers: int = 0
		for left: String in ["lb_slots_jackpot", "slots_coins", "slots_coin_rain", "slots_sparkles", "sfx_slots_*"]:
			leftovers += get_tree().root.find_children(left, "", true, false).size()
		var want_encores: int = look["encores"].size()
		var sfx_ok: bool = s.slots_win_sfx_plays == win_sfx0 + 1 and s.slots_encore_sfx_plays == encores0 + want_encores
		runs_ok = runs_ok and meta_ok and fx_ok and click_ok and freed and leftovers == 0 and sfx_ok
		notes.append("%s: tier=%d meta=%s fx=%s click_through=%s sfx=%s(encores +%d want %d) freed=%s leftovers=%d" % [
			sym, tier, meta_ok, fx_ok, click_ok, sfx_ok, s.slots_encore_sfx_plays - encores0, want_encores, freed, leftovers])
	c.slots_seconds_scale = 1.0
	_report("slots_jackpot_tiers", idle_before and map_ok and bigger and runs_ok,
		"symbol_map=%s each_tier_bigger=%s %s" % [map_ok, bigger, " | ".join(notes)])


## Slots sound toggle and volume (config window, the slot machine row): default
## on / 100 % (RSSlots.SLOTS_SFX_VOLUME_DB, as before the settings existed), the
## controls share the slot machine toggle's row without making it taller. 50 %
## changes the players of a running spin at once (about -6 dB), on the Effects
## bus, whose own volume never changes. Off, or 0 %, a jackpot still plays its
## animation but no sound starts and no sound counter moves; turning it off
## mid-run stops what is playing. Both are saved, and restored at the end.
func _test_slots_sound_settings() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var s: RSSlots = RS.slots
	var st: RSSettings = RS.settings
	var wc: RSWinConfig = RS.win_config
	var path := RSSettings.get_settings_filepath()
	var idle_before: bool = await _slots_idle()
	var default_ok: bool = st.slots_sound_enabled and st.slots_volume_percent == 100 and wc.ck_slots_sound.button_pressed \
		and roundi(wc.sl_slots_volume.value) == 100 and wc.lb_slots_volume_value.text == "100%"
	var ui_ok: bool = wc.ck_slots_sound.get_parent() == wc.hb_slots and wc.sl_slots_volume.get_parent() == wc.hb_slots \
		and wc.lb_slots_volume_value.get_parent() == wc.hb_slots and wc.ck_slots_widget.get_parent() == wc.hb_slots \
		and wc.hb_slots.get_combined_minimum_size().y <= wc.ck_roulette_widget.get_combined_minimum_size().y + 0.5
	var db_ok: bool = is_equal_approx(RSSlots.slots_sfx_db(100), RSSlots.SLOTS_SFX_VOLUME_DB) \
		and absf(RSSlots.slots_sfx_db(50) - (RSSlots.SLOTS_SFX_VOLUME_DB + linear_to_db(0.5))) < 0.01 \
		and is_equal_approx(RSSlots.slots_sfx_db(0), RSSfx.SILENT_DB) and is_equal_approx(RSSlots.slots_sfx_db(-5), RSSfx.SILENT_DB) \
		and is_equal_approx(RSSlots.slots_sfx_db(250), RSSlots.SLOTS_SFX_VOLUME_DB)
	var fx_bus := AudioServer.get_bus_index(RSSfx.EFFECTS_BUS)
	var bus_db0: float = AudioServer.get_bus_volume_db(fx_bus)
	c.slots_seconds_scale = SLOTS_TEST_SCALE

	# A running spin follows the slider, then the toggle.
	_relay_frame("slots", _slots_body("win", ["bell", "bell", "bell"]))
	var layers := _slots_layers()
	var live_ok := false
	var stopped_ok := false
	if layers.size() == 1:
		var spin_p := layers[0].get_node_or_null("sfx_slots_spin") as AudioStreamPlayer
		var win_p := layers[0].get_node_or_null("sfx_slots_win") as AudioStreamPlayer
		var full: bool = is_equal_approx(spin_p.volume_db, RSSlots.SLOTS_SFX_VOLUME_DB)
		wc.sl_slots_volume.value = 50 # value_changed, as a drag does
		live_ok = full and st.slots_volume_percent == 50 and wc.lb_slots_volume_value.text == "50%" \
			and is_equal_approx(spin_p.volume_db, RSSlots.slots_sfx_db(50)) and is_equal_approx(win_p.volume_db, RSSlots.slots_sfx_db(50)) \
			and spin_p.bus == RSSfx.EFFECTS_BUS and win_p.bus == RSSfx.EFFECTS_BUS
		wc.ck_slots_sound.button_pressed = false
		stopped_ok = not st.slots_sound_enabled and not spin_p.playing and not win_p.playing
	var freed: bool = await _slots_idle(c.slots_run_seconds(true) * SLOTS_TEST_SCALE + 2.0)

	# Saved next to everything else.
	RS._flush_settings_save()
	var disk := _reload_settings(path)
	var saved_ok: bool = disk != null and disk.slots_sound_enabled == false and disk.slots_volume_percent == 50 \
		and disk.slots_widget_enabled == st.slots_widget_enabled and disk.effects_volume_percent == st.effects_volume_percent
	disk = null

	# Off, then on at 0 %: a jackpot runs in silence.
	var silent: PackedStringArray = []
	var silent_ok := true
	for off: bool in [true, false]:
		wc.ck_slots_sound.button_pressed = not off
		wc.sl_slots_volume.value = 50 if off else 0
		var runs0: int = c.slots_runs
		var sfx0: int = s.slots_spin_sfx_plays + s.slots_win_sfx_plays + s.slots_encore_sfx_plays
		_relay_frame("slots", _slots_body("win", ["seven", "seven", "seven"]))
		var heard := [_slots_playing_sfx()]
		var done := func() -> bool:
			heard[0] = maxi(heard[0], _slots_playing_sfx())
			return not c.is_slots_running() and _slots_layers().is_empty()
		var ran: bool = c.slots_runs == runs0 + 1 \
			and await _until(done, c.slots_run_seconds(true, RSSlots.SLOTS_TIER_JACKPOT) * SLOTS_TEST_SCALE + 2.0)
		var plays: int = s.slots_spin_sfx_plays + s.slots_win_sfx_plays + s.slots_encore_sfx_plays - sfx0
		silent_ok = silent_ok and ran and plays == 0 and heard[0] == 0
		silent.append("%s: ran=%s plays=%d heard=%d" % ["off" if off else "0%", ran, plays, heard[0]])

	c.slots_seconds_scale = 1.0
	wc.ck_slots_sound.button_pressed = true
	wc.sl_slots_volume.value = 100
	RS._flush_settings_save()
	var disk_end := _reload_settings(path)
	var restored: bool = st.slots_sound_enabled and st.slots_volume_percent == 100 and disk_end != null \
		and disk_end.slots_sound_enabled and disk_end.slots_volume_percent == 100
	var bus_ok: bool = is_equal_approx(AudioServer.get_bus_volume_db(fx_bus), bus_db0)
	_report("slots_sound_settings", idle_before and default_ok and ui_ok and db_ok and live_ok and stopped_ok and freed \
			and saved_ok and silent_ok and restored and bus_ok,
		"default_on_100=%s same_row_same_height=%s db=%s live_50=%s off_stops=%s freed=%s saved=%s silent=%s (%s) restored=%s effects_bus_unchanged=%s" % [
		default_ok, ui_ok, db_ok, live_ok, stopped_ok, freed, saved_ok, silent_ok, " | ".join(silent), restored, bus_ok])


# Allowed gap between a measured slots step and its timeline value (process
# frames), in real seconds: the gap is frame jitter, which does not shrink with
# the timeline.
const SLOTS_DURATION_TOL_S := 0.15
# slots_spin_duration's measured run is shortened to this fraction (reveal at
# 2.85 * 0.4 = 1.14 s). The 1 s the spin grew is then 0.4 s of real time, well
# past SLOTS_DURATION_TOL_S, so the old stops/reveal would still fail; the check
# compares measured / scale against the unscaled timeline with a tolerance of
# SLOTS_DURATION_TOL_S / scale (0.375 s, under half the 1 s difference).
const SLOTS_DURATION_SCALE := 0.4


## Kevin's request: the reels spin ~1 s longer than the first version (stops
## 1.0/1.4/1.8 s, reveal 1.85 s) and nothing after the reveal changes.
## Constants: stops 2.0/2.4/2.8, reveal 2.85, each the old value + 1.0 s; run
## length +1.0 s (win 5.0 -> 6.0, loss 3.45 -> 4.45). Sound alignment: spin.ogg
## (clunks baked in at 1.0/1.4/1.8 s, file untouched) starts in full at
## SLOTS_SFX_SPIN_AT = 1.0, so stop[i] == SLOTS_SFX_SPIN_AT + clunk[i]; a win
## still cuts it at file time 1.85; the lead-in is cut before the file's first
## clunk. Then one real win at slots_seconds_scale SLOTS_DURATION_SCALE, timed
## from the run start and divided by the scale: lead-in at 0, cut ~0.9, spin.ogg
## ~1.0, reels ~2.0/2.4/2.8, reveal and win effects (jingle requested, sparkles
## emitting) ~2.85 (reels and reveal against the hard-coded old + 1 s, not the
## constants), each within SLOTS_DURATION_TOL_S of real time, and the reveal
## closer to old + 1 s than to the old 1.85. The run is ended right after the
## reveal (layer freed, as when it is freed from outside), so the flash, hold
## and fade (covered by slots_win) are not waited for. Takes ~1.2 s.
func _test_slots_spin_duration() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var s: RSSlots = RS.slots
	var eps := 0.001
	var old_stops := [1.0, 1.4, 1.8]
	var stops: Array = RSSlots.SLOTS_REEL_STOPS
	var clunks: Array = RSSlots.SLOTS_SFX_CLUNKS
	var consts_ok: bool = stops.size() == 3 and clunks.size() == 3 \
		and absf(RSSlots.SLOTS_REVEAL - (1.85 + 1.0)) < eps \
		and absf(c.slots_run_seconds(true) - (5.0 + 1.0)) < eps \
		and absf(c.slots_run_seconds(false) - (3.45 + 1.0)) < eps
	var align_ok: bool = consts_ok
	if consts_ok:
		for i in 3:
			var stop: float = stops[i]
			var clunk: float = clunks[i]
			var old_stop: float = old_stops[i]
			if absf(stop - (old_stop + 1.0)) >= eps:
				consts_ok = false
			# Kevin's spin.ogg: clunks at 1.0/1.4/1.8 s of the file.
			if absf(clunk - old_stop) >= eps or absf(stop - (RSSlots.SLOTS_SFX_SPIN_AT + clunk)) >= eps:
				align_ok = false
		var first_clunk: float = clunks[0]
		align_ok = align_ok and RSSlots.SLOTS_SFX_LEAD_IN_S < first_clunk \
			and RSSlots.SLOTS_SFX_LEAD_IN_S <= RSSlots.SLOTS_SFX_SPIN_AT \
			and absf(RSSlots.SLOTS_REVEAL - RSSlots.SLOTS_SFX_SPIN_AT - 1.85) < eps

	var k := SLOTS_DURATION_SCALE
	var idle_before: bool = await _slots_idle()
	c.slots_seconds_scale = k
	var win_sfx_before: int = c.slots_win_sfx_plays
	var body := _slots_body("win", ["star", "star", "star"])
	_relay_frame("slots", body)
	var spin_id := str(body["spin_id"])
	var started: bool = await _until(func(): return _slots_layers().size() == 1 \
		and str(s.slots_marks.get("spin_id", "")) == spin_id, 1.0)
	# Win effects right after the reveal: sparkles emitting, jingle requested
	# (glow and the rest are covered by slots_win).
	var fx_seen := [false]
	var at_reveal := func() -> bool:
		if not s.slots_marks.has("win_fx"):
			return false
		var live := _slots_layers()
		if live.size() == 1:
			var root := live[0].get_node_or_null("Slots") as Control
			var sparkles: CPUParticles2D = null
			if root:
				sparkles = root.find_child("slots_sparkles", true, false) as CPUParticles2D
			fx_seen[0] = sparkles != null and sparkles.emitting and c.slots_win_sfx_plays == win_sfx_before + 1
		return true
	var revealed := false
	if started:
		revealed = await _until(at_reveal, (1.85 + 1.0) * k + 2.0)
	var marks: Dictionary = s.slots_marks.duplicate()
	# End the run here: the flash, hold and fade are slots_win's. Stop the
	# players and free the layer, as RSSlots._slots_finish does (its tweens and
	# sparkles go with it); nothing is queued, so nothing starts after it.
	for layer in _slots_layers():
		for n: Node in layer.find_children("*", "AudioStreamPlayer", false, false):
			(n as AudioStreamPlayer).stop()
		layer.queue_free()
	var freed: bool = await _slots_idle(1.0)
	c.slots_seconds_scale = 1.0
	await get_tree().process_frame
	var leftovers: int = get_tree().get_nodes_in_group(RSCustom.SLOTS_GROUP).size() \
		+ get_tree().root.find_children("slots_glow", "", true, false).size() \
		+ get_tree().root.find_children("slots_sparkles", "", true, false).size() \
		+ get_tree().root.find_children("sfx_slots_*", "AudioStreamPlayer", true, false).size()
	# Expected times in unscaled seconds. Reels and reveal are the old values
	# + 1 s written out, so a timeline back at the old times fails here even if
	# the constants were changed with it.
	var want := {}
	if RSSlots.SLOTS_SFX_LEAD_IN_S > 0.0:
		want["lead_in"] = 0.0
		want["lead_in_cut"] = RSSlots.SLOTS_SFX_LEAD_IN_S
	want["spin_sfx"] = RSSlots.SLOTS_SFX_SPIN_AT
	for i in old_stops.size():
		want["reel_%d" % (i + 1)] = float(old_stops[i]) + 1.0
	want["reveal"] = 1.85 + 1.0
	want["win_fx"] = 1.85 + 1.0
	var timed_ok: bool = revealed and str(marks.get("spin_id", "")) == spin_id
	var got := PackedStringArray()
	for key: String in want:
		var t := float(marks.get(key, -1.0))
		var t_unscaled := t / k if t >= 0.0 else -1.0
		got.append("%s=%.2f" % [key, t_unscaled])
		# Process-frame granularity either way (a frame's delta can include time
		# from before the run started): SLOTS_DURATION_TOL_S of real time.
		if t < 0.0 or absf(t_unscaled - float(want[key])) > SLOTS_DURATION_TOL_S / k:
			timed_ok = false
	var reveal_t := float(marks.get("reveal", -1.0))
	var reveal_unscaled := reveal_t / k if reveal_t >= 0.0 else -1.0
	# Nearer old + 1 s (2.85) than the old 1.85.
	var longer: bool = reveal_unscaled >= 1.85 + 0.5
	var ok: bool = consts_ok and align_ok and idle_before and started and timed_ok and longer and fx_seen[0] \
		and freed and leftovers == 0
	_report("slots_spin_duration", ok, "consts=%s (stops %s, reveal %.2f, run win %.2f / lose %.2f) sfx_aligned=%s (spin.ogg at %.2f, clunks %s, lead-in %.2f) measured=%s at scale %.2f, unscaled [%s] (tol %.3f) reveal_after_old_plus_1s=%s win_fx=%s freed=%s leftovers=%d" % [
		consts_ok, stops, RSSlots.SLOTS_REVEAL, c.slots_run_seconds(true), c.slots_run_seconds(false),
		align_ok, RSSlots.SLOTS_SFX_SPIN_AT, clunks, RSSlots.SLOTS_SFX_LEAD_IN_S, timed_ok, k, ", ".join(got),
		SLOTS_DURATION_TOL_S / k, longer, fx_seen[0], freed, leftovers])


## The same spin_id twice (a replayed frame) plays once; a third copy after the
## run has finished is still ignored. Both frames advance the cursor.
func _test_slots_dedupe() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var idle_before: bool = await _slots_idle()
	c.slots_seconds_scale = SLOTS_TEST_SCALE
	var runs_before: int = c.slots_runs
	var dup_before: int = c.slots_duplicates
	var body := _slots_body("lose", ["lemon", "lemon", "star"])
	_relay_frame("slots", body)
	var seq := _relay_frame("slots", body)
	var one_run: bool = c.slots_runs == runs_before + 1 and c.slots_duplicates == dup_before + 1 \
		and _slots_layers().size() == 1 and not c.is_slots_queued()
	var cursor_ok: bool = RS.nivek_relay._last_seq == seq
	var freed: bool = await _slots_idle(c.slots_run_seconds(false) * SLOTS_TEST_SCALE + 2.0)
	_relay_frame("slots", body)
	var late_ignored: bool = c.slots_runs == runs_before + 1 and c.slots_duplicates == dup_before + 2 \
		and _slots_layers().is_empty()
	var bounded: bool = c._slots_seen.size() <= RSCustom.SLOTS_SEEN_CAP
	c.slots_seconds_scale = 1.0
	_report("slots_dedupe", idle_before and one_run and cursor_ok and freed and late_ignored and bounded,
		"one_run=%s runs=%d duplicates=%d cursor=%s freed=%s late_replay_ignored=%s seen=%d (cap %d)" % [
		one_run, c.slots_runs - runs_before, c.slots_duplicates - dup_before, cursor_ok, freed, late_ignored,
		c._slots_seen.size(), RSCustom.SLOTS_SEEN_CAP])


## Staleness (RSCustom.slots_stale_reason), live vs replay. The PC clock must
## not decide whether a live spin plays:
##   live (after "ready"):
##     - created_at and ts 120 s behind the local clock (PC clock fast) plays;
##     - created_at 20 s in the future plays; no created_at plays;
##     - relayed (server ts) 120 s after its created_at is dropped;
##   replay (before "ready"; held by the relay until ready):
##     - a spin 120 s older than the newest ts of the backlog is dropped even
##       though the local clock calls it fresh (it is in the local future);
##     - a spin without any timestamp is dropped; one 120 s old is dropped;
##     - a fresh replayed spin plays.
## Dropped spins spawn nothing and every frame advances the cursor. Also checks
## slots_stale_reason, the timestamp parser and RSNivekRelay.frame_ts on fixed
## values (no clock involved).
func _test_slots_stale() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var relay: RSNivekRelay = RS.nivek_relay
	var idle_before: bool = await _slots_idle()
	c.slots_seconds_scale = SLOTS_TEST_SCALE
	var run_s: float = c.slots_run_seconds(false) * SLOTS_TEST_SCALE + 2.0
	var runs_before: int = c.slots_runs
	var stale_before: int = c.slots_stale
	var ready_msg := JSON.stringify({"type": "ready"}).to_utf8_buffer()

	# --- live ---
	relay._ready_seen = true
	relay._newest_ts = -1.0
	var skew_t := _slots_time(-120)
	_relay_frame("slots", _slots_body("lose", ["cherry", "lemon", "bell"], skew_t), skew_t)
	var skew_played: bool = c.slots_runs == runs_before + 1 and c.slots_stale == stale_before
	var future_body := _slots_body("lose", ["bar", "seven", "cherry"], _slots_time(20))
	_relay_frame("slots", future_body)
	var future_queued: bool = c.is_slots_queued() and c.slots_pending_spin_id() == str(future_body["spin_id"])
	var freed_two: bool = await _slots_idle(2.0 * run_s)
	var no_time := _slots_body("lose", ["star", "bell", "bar"])
	no_time.erase("created_at")
	_relay_frame("slots", no_time)
	var missing_played: bool = c.slots_runs == runs_before + 3 and c.slots_stale == stale_before
	var freed_one: bool = await _slots_idle(run_s)
	var freed_live: bool = freed_two and freed_one
	var seq_late := _relay_frame("slots", _slots_body("lose", ["seven", "star", "cherry"], _slots_time(-120)), _slots_time(0))
	var late_dropped: bool = c.slots_stale == stale_before + 1 and c.slots_runs == runs_before + 3 \
		and _slots_layers().is_empty()
	var cursor_live: bool = relay._last_seq == seq_late and _slots_cursor_file() == str(seq_late)
	var live_ok: bool = skew_played and future_queued and missing_played and late_dropped and cursor_live and freed_live

	# --- replay 1: an older spin, then a newer backlog event (as after a restart) ---
	relay._ready_seen = false
	relay._newest_ts = -1.0
	var old_t := _slots_time(480) # local future: the PC clock alone would play it
	_relay_frame("slots", _slots_body("lose", ["lemon", "cherry", "seven"], old_t), old_t)
	var seq_newer := _relay_frame("redemption", {"user_login": SMOKE_USER}, _slots_time(600))
	var held: bool = relay._replayed_slots.size() == 1 and c.slots_runs == runs_before + 3 \
		and c.slots_stale == stale_before + 1 and _slots_layers().is_empty()
	var cursor_replay: bool = relay._last_seq == seq_newer and _slots_cursor_file() == str(seq_newer)
	relay._on_message(ready_msg)
	var server_dropped: bool = relay._replayed_slots.is_empty() and c.slots_stale == stale_before + 2 \
		and c.slots_runs == runs_before + 3 and _slots_layers().is_empty()
	var replay1_ok: bool = held and cursor_replay and server_dropped

	# --- replay 2: 120 s old, no timestamp at all, fresh ---
	relay._ready_seen = false
	relay._newest_ts = -1.0
	var stale_t := _slots_time(-120)
	_relay_frame("slots", _slots_body("lose", ["bell", "lemon", "bar"], stale_t), stale_t)
	var untimed := _slots_body("lose", ["cherry", "bar", "lemon"])
	untimed.erase("created_at")
	_relay_frame("slots", untimed)
	var fresh_t := _slots_time(0)
	var seq_fresh := _relay_frame("slots", _slots_body("lose", ["seven", "bell", "star"], fresh_t), fresh_t)
	var held_three: bool = relay._replayed_slots.size() == 3 and c.slots_runs == runs_before + 3 \
		and _slots_layers().is_empty() and relay._last_seq == seq_fresh
	relay._on_message(ready_msg)
	var replay_mix: bool = c.slots_stale == stale_before + 4 and c.slots_runs == runs_before + 4
	var freed_replay: bool = await _slots_idle(run_s)
	var replay2_ok: bool = held_three and replay_mix and freed_replay and _slots_cursor_file() == str(seq_fresh)
	relay._ready_seen = true
	relay._newest_ts = -1.0

	# --- fixed values ---
	var ref := float(Time.get_unix_time_from_datetime_string("2026-12-05T20:15:00"))
	var parse_ok: bool = RSCustom.slots_parse_time("2026-12-05T20:15:00Z") == ref \
		and is_equal_approx(RSCustom.slots_parse_time("2026-12-05T20:15:00.5Z"), ref + 0.5) \
		and is_equal_approx(RSCustom.slots_parse_time("2026-12-05T20:14:55.250Z"), ref - 4.75) \
		and RSCustom.slots_parse_time("2026-12-05T21:15:00+01:00") == ref \
		and RSCustom.slots_parse_time("not a date") < 0.0 \
		and RSCustom.slots_parse_time("") < 0.0 \
		and RSCustom.slots_parse_time("2026-02-30T00:00:00Z") < 0.0 \
		and RSNivekRelay.frame_ts({"ts": "2026-12-05T20:15:00Z"}) == ref \
		and RSNivekRelay.frame_ts({"ts": ref}) == ref \
		and is_equal_approx(RSNivekRelay.frame_ts({"ts": ref * 1000.0}), ref) \
		and RSNivekRelay.frame_ts({}) < 0.0 \
		and RSNivekRelay.frame_ts({"ts": "soon"}) < 0.0
	var before := "2026-12-05T20:13:00Z" # ref - 120
	var ahead := "2026-12-05T20:15:20Z" # ref + 20
	var reason_ok: bool = RSCustom.slots_stale_reason(before, {}, ref) == "" \
		and RSCustom.slots_stale_reason(before, {"replay": false, "ts": ref - 120.0, "newest_ts": ref}, ref + 3600.0) == "" \
		and RSCustom.slots_stale_reason(ahead, {}, ref) == "" \
		and RSCustom.slots_stale_reason("", {"ts": ref}, ref) == "" \
		and RSCustom.slots_stale_reason(before, {"ts": ref}, ref) != "" \
		and RSCustom.slots_stale_reason(before, {"replay": true, "ts": ref - 120.0, "newest_ts": ref}, ref - 600.0) != "" \
		and RSCustom.slots_stale_reason(before, {"replay": true, "ts": ref - 120.0, "newest_ts": ref - 120.0}, ref) != "" \
		and RSCustom.slots_stale_reason("", {"replay": true, "ts": -1.0, "newest_ts": ref}, ref) != "" \
		and RSCustom.slots_stale_reason("2026-12-05T20:15:00Z", {"replay": true, "ts": ref, "newest_ts": ref + 5.0}, ref + 5.0) == "" \
		and RSCustom.slots_stale_reason(ahead, {"replay": true, "ts": ref + 20.0, "newest_ts": ref + 20.0}, ref) == ""
	c.slots_seconds_scale = 1.0
	_report("slots_stale", idle_before and live_ok and replay1_ok and replay2_ok and parse_ok and reason_ok,
		"live: skew_plays=%s future_plays=%s missing_plays=%s relayed_late_dropped=%s cursor=%s freed=%s | replay: held=%s cursor=%s server_ts_dropped=%s | replay2: held=%s old+untimed_dropped_fresh_played=%s freed=%s | parse=%s reasons=%s stale=%d runs=%d" % [
		skew_played, future_queued, missing_played, late_dropped, cursor_live, freed_live, held, cursor_replay,
		server_dropped, held_three, replay_mix, freed_replay, parse_ok, reason_ok,
		c.slots_stale - stale_before, c.slots_runs - runs_before])


## Queue of one: a second spin during a run waits; a third replaces the waiting
## one (slots_dropped); the newest then plays after the first, never two layers
## at once, and both runs free their layer.
func _test_slots_queue() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var idle_before: bool = await _slots_idle()
	c.slots_seconds_scale = SLOTS_TEST_SCALE
	var runs_before: int = c.slots_runs
	var dropped_before: int = c.slots_dropped
	var spin_sfx_before: int = c.slots_spin_sfx_plays
	var win_sfx_before: int = c.slots_win_sfx_plays
	var first_body := _slots_body("win", ["bar", "bar", "bar"])
	var second_body := _slots_body("lose", ["star", "seven", "star"])
	var third_body := _slots_body("lose", ["bell", "cherry", "lemon"])
	_relay_frame("slots", first_body)
	var first: bool = c.is_slots_running() and c.slots_runs == runs_before + 1
	_relay_frame("slots", second_body)
	var queued: bool = c.is_slots_queued() and c.slots_pending_spin_id() == str(second_body["spin_id"])
	_relay_frame("slots", third_body)
	var replaced: bool = c.slots_dropped == dropped_before + 1 \
		and c.slots_pending_spin_id() == str(third_body["spin_id"])
	var not_stacked: bool = _slots_layers().size() == 1 and c.slots_runs == runs_before + 1

	var max_layers := [0]
	var max_playing := [_slots_playing_sfx()]
	var next_id := [""]
	var second_started := func() -> bool:
		var live := _slots_layers()
		max_layers[0] = maxi(max_layers[0], live.size())
		max_playing[0] = maxi(max_playing[0], _slots_playing_sfx())
		if c.slots_runs != runs_before + 2:
			return false
		if live.size() == 1:
			next_id[0] = str(live[0].get_meta("slots_spin_id", ""))
		return true
	var all_done := func() -> bool:
		max_layers[0] = maxi(max_layers[0], _slots_layers().size())
		max_playing[0] = maxi(max_playing[0], _slots_playing_sfx())
		return not c.is_slots_running() and not c.is_slots_queued() and _slots_layers().is_empty()
	var run_s: float = c.slots_run_seconds(true, RSSlots.SLOTS_TIER_BIG) * SLOTS_TEST_SCALE + 2.0
	var second: bool = await _until(second_started, run_s)
	var finished: bool = await _until(all_done, run_s)
	c.slots_seconds_scale = 1.0
	var total_runs: int = c.slots_runs - runs_before
	var newest_ran: bool = next_id[0] == str(third_body["spin_id"])
	# One spin sound per started run, one jingle for the (first, winning) run,
	# and never two slots sounds at once (the finished run's are stopped).
	var spin_sfx: int = c.slots_spin_sfx_plays - spin_sfx_before
	var win_sfx: int = c.slots_win_sfx_plays - win_sfx_before
	var sfx_ok: bool = spin_sfx == 2 and win_sfx == 1 and max_playing[0] <= 1
	var ok: bool = idle_before and first and queued and replaced and not_stacked and second and newest_ran \
		and finished and max_layers[0] <= 1 and total_runs == 2 and c.slots_dropped == dropped_before + 1 and sfx_ok
	_report("slots_queue", ok, "first=%s queued=%s third_replaced_pending=%s not_stacked=%s queued_ran=%s newest=%s freed=%s max_layers=%d runs=%d dropped=%d sfx=%s (spin %d, win %d, max_playing %d)" % [
		first, queued, replaced, not_stacked, second, newest_ran, finished, max_layers[0], total_runs,
		c.slots_dropped - dropped_before, sfx_ok, spin_sfx, win_sfx, max_playing[0]])


## "Slot machine widget" off (config window): a spin spawns nothing but is still
## remembered (no replay once it's back on) and still advances the cursor.
func _test_slots_disabled() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var wc: RSWinConfig = RS.win_config
	var idle_before: bool = await _slots_idle()
	var default_on: bool = RS.settings.slots_widget_enabled and wc.ck_slots_widget.button_pressed
	wc._on_ck_slots_widget_toggled(false)
	var turned_off: bool = RS.settings.slots_widget_enabled == false
	var runs_before: int = c.slots_runs
	var suppressed_before: int = c.slots_suppressed
	var dup_before: int = c.slots_duplicates
	var spin_sfx_before: int = c.slots_spin_sfx_plays
	var win_sfx_before: int = c.slots_win_sfx_plays
	var body := _slots_body("win", ["star", "star", "star"])
	var seq := _relay_frame("slots", body)
	await get_tree().process_frame
	# Nothing at all: no layer, so no sound, back-light or sparkles either.
	var hidden: bool = c.slots_suppressed == suppressed_before + 1 and c.slots_runs == runs_before \
		and _slots_layers().is_empty() and c.slots_spin_sfx_plays == spin_sfx_before \
		and c.slots_win_sfx_plays == win_sfx_before \
		and get_tree().root.find_children("slots_glow", "", true, false).is_empty() \
		and get_tree().root.find_children("slots_sparkles", "", true, false).is_empty()
	var cursor_ok: bool = RS.nivek_relay._last_seq == seq and _slots_cursor_file() == str(seq)
	wc._on_ck_slots_widget_toggled(true)
	_relay_frame("slots", body)
	await get_tree().process_frame
	var still_deduped: bool = c.slots_duplicates == dup_before + 1 and c.slots_runs == runs_before \
		and _slots_layers().is_empty() and c.slots_spin_sfx_plays == spin_sfx_before \
		and c.slots_win_sfx_plays == win_sfx_before
	var back_on: bool = RS.settings.slots_widget_enabled == true
	_report("slots_disabled", idle_before and default_on and turned_off and hidden and cursor_ok and still_deduped and back_on,
		"default_on=%s toggle_off=%s nothing_spawned=%s cursor=%s deduped_after_reenable=%s back_on=%s" % [
		default_on, turned_off, hidden, cursor_ok, still_deduped, back_on])


## Payloads that break the contract spawn nothing, raise no error, are counted
## in slots_invalid, and still advance the cursor. A non-object payload is
## dropped by the relay itself.
func _test_slots_malformed() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var idle_before: bool = await _slots_idle()
	var runs_before: int = c.slots_runs
	var invalid_before: int = c.slots_invalid
	var cases: Array[Dictionary] = []
	cases.append(_slots_body("lose", ["cherry", "bell"])) # 2 symbols
	cases.append(_slots_body("lose", ["cherry", "bell", "bar", "star"])) # 4 symbols
	cases.append(_slots_body("jackpot", ["seven", "seven", "seven"])) # bad result
	cases.append(_slots_body("lose", ["cherry", "banana", "bar"])) # unknown symbol
	cases.append(_slots_body("lose", [1, 2, 3])) # not strings
	cases.append(_slots_body("win", ["cherry", "bell", "bar"])) # win without three of a kind
	cases.append(_slots_body("lose", ["bell", "bell", "bell"])) # loss with three of a kind
	var no_id := _slots_body("win", ["seven", "seven", "seven"])
	no_id.erase("spin_id")
	cases.append(no_id)
	var no_symbols := _slots_body("lose", [])
	no_symbols.erase("symbols")
	cases.append(no_symbols)
	var string_symbols := _slots_body("lose", [])
	string_symbols["symbols"] = "cherry,bell,bar"
	cases.append(string_symbols)
	cases.append({})
	for body in cases:
		_relay_frame("slots", body)
	_seq += 1
	var frame := {"type": "event", "event": {"seq": _seq, "kind": "slots", "data": "oops"}}
	RS.nivek_relay._on_message(JSON.stringify(frame).to_utf8_buffer())
	await get_tree().process_frame
	var all_invalid: bool = c.slots_invalid == invalid_before + cases.size()
	var nothing: bool = c.slots_runs == runs_before and _slots_layers().is_empty() and not c.is_slots_queued()
	var cursor_ok: bool = RS.nivek_relay._last_seq == _seq and _slots_cursor_file() == str(_seq)
	_report("slots_malformed", idle_before and all_invalid and nothing and cursor_ok,
		"invalid=%d/%d nothing_spawned=%s cursor=%s" % [c.slots_invalid - invalid_before, cases.size(), nothing, cursor_ok])


## The persisted cursor (user://nivek_relay_cursor.txt, in the throwaway data
## dir) follows a played slots event and then an unknown event kind.
func _test_slots_cursor() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var idle_before: bool = await _slots_idle()
	c.slots_seconds_scale = SLOTS_TEST_SCALE
	var slots_seq := _relay_frame("slots", _slots_body("lose", ["star", "bar", "star"]))
	var after_slots := _slots_cursor_file()
	var unknown_seq := _relay_frame("smoke_unknown_kind", {"user_login": SMOKE_USER})
	var after_unknown := _slots_cursor_file()
	var freed: bool = await _slots_idle(c.slots_run_seconds(false) * SLOTS_TEST_SCALE + 2.0)
	c.slots_seconds_scale = 1.0
	var ok: bool = idle_before and after_slots == str(slots_seq) and after_unknown == str(unknown_seq) \
		and RS.nivek_relay._last_seq == unknown_seq and freed
	_report("slots_cursor", ok, "after_slots=%s (sent %d) after_unknown=%s (sent %d) freed=%s" % [
		after_slots, slots_seq, after_unknown, unknown_seq, freed])


# ============================ roulette ========================================
# All roulette checks feed relay frames through RSNivekRelay._on_message (no
# network), like the slots checks, and run at ROULETTE_TEST_SCALE. Each check
# waits until no roulette layer is left before it reports.

## Live roulette layers: group RSRoulette.ROULETTE_GROUP, not queued for deletion.
func _roulette_layers() -> Array[Node]:
	var out: Array[Node] = []
	for n in get_tree().get_nodes_in_group(RSRoulette.ROULETTE_GROUP):
		if not n.is_queued_for_deletion():
			out.append(n)
	return out


## A payload shaped like nivek's roulette contract with a new spin_id and,
## unless given, a fresh created_at. A win is a straight bet on the pocket
## (bet 10, payout 360); a loss is a bet on the other colour (or red for 0).
func _roulette_body(pocket: int, result: String, created_at: String = "") -> Dictionary:
	_roulette_n += 1
	var color := RSRoulette.pocket_color(pocket)
	var bet_type := "straight" if result == "win" else ("black" if color == "red" else "red")
	return {
		"spin_id": "smoke-roulette-%d" % _roulette_n,
		"user": "RsoSmokeUser",
		"bet_type": bet_type,
		"bet_value": str(pocket) if bet_type == "straight" else "",
		"pocket": pocket,
		"color": color,
		"result": result,
		"bet": 10,
		"payout": 360 if result == "win" else 0,
		"new_balance": 500,
		"unit_name": "coins",
		"created_at": created_at if not created_at.is_empty() else _slots_time(),
	}


## Waits until no roulette run is playing or queued and no layer is left.
func _roulette_idle(timeout_s: float = 6.0) -> bool:
	var r: RSRoulette = RS.roulette
	return await _until(func(): return not r.is_running() and not r.is_queued() and _roulette_layers().is_empty(), timeout_s)


## The wheel lands the server-picked pocket under the pointer. Static: every
## pocket from several start angles (target_angle / pocket_at_pointer, at least
## ROULETTE_TURNS full turns, less than one more), the 37-pocket European order
## (each of 0..36 once, 0 first) and colours (0 green, 18 red, 18 black). Live:
## pockets 0, 26 (loss) and 17 (win) through relay frames: one layer with the
## spin's metas, the pocket under the pointer when the wheel stops is the sent
## one, labels show the user, the bet, "<pocket> <COLOR>" and on the win
## "+360 coins"; the layer is freed after the run.
func _test_roulette_lands() -> void:
	_begin()
	var r: RSRoulette = RS.roulette
	var idle_before: bool = await _roulette_idle()
	var bad := PackedStringArray()
	for p in RSRoulette.ROULETTE_POCKETS:
		for from: float in [0.0, 1.234, -7.5, TAU * 3.3]:
			var a := RSRoulette.target_angle(p, from)
			var min_a: float = from + TAU * RSRoulette.ROULETTE_TURNS - 0.0001
			if RSRoulette.pocket_at_pointer(a) != p or a < min_a or a > min_a + TAU + 0.0002:
				bad.append("%d@%.2f" % [p, from])
	var order: Array[int] = RSRoulette.ROULETTE_ORDER.duplicate()
	order.sort()
	var order_ok: bool = order.size() == 37 and RSRoulette.ROULETTE_ORDER[0] == 0
	for i in order.size():
		order_ok = order_ok and order[i] == i
	var reds := 0
	var blacks := 0
	for p in 37:
		match RSRoulette.pocket_color(p):
			"red": reds += 1
			"black": blacks += 1
	var colors_ok: bool = RSRoulette.pocket_color(0) == "green" and RSRoulette.pocket_color(32) == "red" \
		and RSRoulette.pocket_color(15) == "black" and reds == 18 and blacks == 18
	var static_ok: bool = bad.is_empty() and order_ok and colors_ok

	r.roulette_seconds_scale = ROULETTE_TEST_SCALE
	var live_ok := true
	var details := PackedStringArray()
	for pocket: int in [0, 26, 17]:
		var win := pocket == 17
		var body := _roulette_body(pocket, "win" if win else "loss")
		var spin_id := str(body["spin_id"])
		var runs0: int = r.roulette_runs
		var spin_sfx0: int = r.roulette_spin_sfx_plays
		var win_sfx0: int = r.roulette_win_sfx_plays
		_relay_frame("roulette", body)
		var started: bool = await _until(func(): return r.roulette_runs == runs0 + 1 and _roulette_layers().size() == 1 \
			and str(r.roulette_marks.get("spin_id", "")) == spin_id, 1.0)
		var layer: CanvasLayer = _roulette_layers()[0] as CanvasLayer if started else null
		var meta_ok: bool = layer != null and layer.layer == RSRoulette.ROULETTE_LAYER \
			and str(layer.get_meta("roulette_spin_id", "")) == spin_id \
			and int(layer.get_meta("roulette_pocket", -1)) == pocket
		var run_s: float = r.run_seconds(win) * ROULETTE_TEST_SCALE + 2.0
		var landed_ok: bool = await _until(func(): return r.roulette_marks.has("landed"), run_s)
		var landed: int = int(r.roulette_marks.get("landed", -1))
		var wheel_pocket := -1
		var labels_ok := false
		if is_instance_valid(layer):
			var wheel := layer.get_node_or_null("Roulette/wheel") as RSRoulette.RouletteWheel
			wheel_pocket = RSRoulette.pocket_at_pointer(wheel.angle) if wheel != null else -1
			var lb_name := layer.get_node_or_null("Roulette/lb_roulette_name") as Label
			var lb_bet := layer.get_node_or_null("Roulette/lb_roulette_bet") as Label
			var lb_result := layer.get_node_or_null("Roulette/lb_roulette_result") as Label
			var lb_amount := layer.get_node_or_null("Roulette/lb_roulette_amount") as Label
			var color := RSRoulette.pocket_color(pocket).to_upper()
			labels_ok = lb_name != null and lb_name.text == "RsoSmokeUser" \
				and lb_bet != null and lb_bet.text.begins_with("10 coins on ") \
				and lb_result != null and lb_result.text == "%d %s" % [pocket, color] \
				and lb_amount != null and lb_amount.text == ("+360 coins" if win else "-10 coins")
		var freed: bool = await _roulette_idle(run_s)
		var sfx_ok: bool = r.roulette_spin_sfx_plays == spin_sfx0 + 1 \
			and r.roulette_win_sfx_plays == win_sfx0 + (1 if win else 0)
		var ok: bool = started and meta_ok and landed_ok and landed == pocket and wheel_pocket == pocket \
			and labels_ok and freed and sfx_ok
		live_ok = live_ok and ok
		details.append("%d:%s(landed %d wheel %d meta=%s labels=%s sfx=%s freed=%s)" % [
			pocket, "ok" if ok else "FAIL", landed, wheel_pocket, meta_ok, labels_ok, sfx_ok, freed])
	r.roulette_seconds_scale = 1.0
	var sfx_loaded: bool = r._spin_sfx != null and r._win_sfx != null
	_report("roulette_lands", idle_before and static_ok and live_ok and sfx_loaded,
		"static=%s (bad %s order=%s colors=%s) sfx_loaded=%s live: %s" % [
		static_ok, ",".join(bad.slice(0, 5)), order_ok, colors_ok, sfx_loaded, " ".join(details)])


## The same spin_id twice spins once (roulette_duplicates); a resend after the
## run is still ignored; the seen set stays bounded.
func _test_roulette_dedupe() -> void:
	_begin()
	var r: RSRoulette = RS.roulette
	var idle_before: bool = await _roulette_idle()
	r.roulette_seconds_scale = ROULETTE_TEST_SCALE
	var runs0: int = r.roulette_runs
	var dup0: int = r.roulette_duplicates
	var body := _roulette_body(5, "loss")
	_relay_frame("roulette", body)
	var seq := _relay_frame("roulette", body)
	var one_run: bool = r.roulette_runs == runs0 + 1 and r.roulette_duplicates == dup0 + 1 \
		and _roulette_layers().size() == 1 and not r.is_queued()
	var cursor_ok: bool = RS.nivek_relay._last_seq == seq
	var freed: bool = await _roulette_idle(r.run_seconds(false) * ROULETTE_TEST_SCALE + 2.0)
	_relay_frame("roulette", body)
	var late_ignored: bool = r.roulette_runs == runs0 + 1 and r.roulette_duplicates == dup0 + 2 \
		and _roulette_layers().is_empty()
	var bounded: bool = r._seen.size() <= RSRoulette.ROULETTE_SEEN_CAP
	r.roulette_seconds_scale = 1.0
	_report("roulette_dedupe", idle_before and one_run and cursor_ok and freed and late_ignored and bounded,
		"one_run=%s runs=%d duplicates=%d cursor=%s freed=%s late_replay_ignored=%s seen=%d" % [
		one_run, r.roulette_runs - runs0, r.roulette_duplicates - dup0, cursor_ok, freed, late_ignored, r._seen.size()])


## Queue of one: a second spin waits, a third replaces it (roulette_dropped);
## the newest plays after the first, never two layers at once.
func _test_roulette_queue() -> void:
	_begin()
	var r: RSRoulette = RS.roulette
	var idle_before: bool = await _roulette_idle()
	r.roulette_seconds_scale = ROULETTE_TEST_SCALE
	var runs0: int = r.roulette_runs
	var dropped0: int = r.roulette_dropped
	var first := _roulette_body(1, "loss")
	var second := _roulette_body(2, "loss")
	var third := _roulette_body(3, "loss")
	_relay_frame("roulette", first)
	_relay_frame("roulette", second)
	var queued: bool = r.is_queued() and r.pending_spin_id() == str(second["spin_id"])
	_relay_frame("roulette", third)
	var replaced: bool = r.roulette_dropped == dropped0 + 1 and r.pending_spin_id() == str(third["spin_id"]) \
		and _roulette_layers().size() == 1 and r.roulette_runs == runs0 + 1
	var max_layers := [0]
	var next_id := [""]
	var second_started := func() -> bool:
		var live := _roulette_layers()
		max_layers[0] = maxi(max_layers[0], live.size())
		if r.roulette_runs != runs0 + 2:
			return false
		if live.size() == 1:
			next_id[0] = str(live[0].get_meta("roulette_spin_id", ""))
		return true
	var run_s: float = r.run_seconds(false) * ROULETTE_TEST_SCALE + 2.0
	var ran: bool = await _until(second_started, run_s)
	var freed: bool = await _roulette_idle(run_s)
	r.roulette_seconds_scale = 1.0
	var ok: bool = idle_before and queued and replaced and ran and next_id[0] == str(third["spin_id"]) \
		and max_layers[0] <= 1 and freed and r.roulette_runs == runs0 + 2
	_report("roulette_queue", ok, "queued=%s third_replaced=%s queued_ran=%s newest=%s max_layers=%d runs=%d dropped=%d freed=%s" % [
		queued, replaced, ran, next_id[0] == str(third["spin_id"]), max_layers[0], r.roulette_runs - runs0,
		r.roulette_dropped - dropped0, freed])


## Stale spins (> 30 s) are dropped: live, a spin the relay logged 120 s after
## its created_at; replayed (held until "ready"), one 120 s older than the
## newest relay ts, while a fresh replayed spin in the same backlog plays.
## Every frame advances the cursor.
func _test_roulette_stale() -> void:
	_begin()
	var r: RSRoulette = RS.roulette
	var relay: RSNivekRelay = RS.nivek_relay
	var idle_before: bool = await _roulette_idle()
	r.roulette_seconds_scale = ROULETTE_TEST_SCALE
	var runs0: int = r.roulette_runs
	var stale0: int = r.roulette_stale
	relay._ready_seen = true
	relay._newest_ts = -1.0
	var seq_late := _relay_frame("roulette", _roulette_body(7, "loss", _slots_time(-120)), _slots_time(0))
	var live_dropped: bool = r.roulette_stale == stale0 + 1 and r.roulette_runs == runs0 \
		and _roulette_layers().is_empty() and relay._last_seq == seq_late
	relay._ready_seen = false
	relay._newest_ts = -1.0
	var old_t := _slots_time(-120)
	_relay_frame("roulette", _roulette_body(8, "loss", old_t), old_t)
	var fresh_t := _slots_time(0)
	var seq_fresh := _relay_frame("roulette", _roulette_body(9, "loss", fresh_t), fresh_t)
	var held: bool = relay._replayed_roulette.size() == 2 and r.roulette_runs == runs0 \
		and relay._last_seq == seq_fresh
	relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())
	var replay_ok: bool = relay._replayed_roulette.is_empty() and r.roulette_stale == stale0 + 2 \
		and r.roulette_runs == runs0 + 1
	var freed: bool = await _roulette_idle(r.run_seconds(false) * ROULETTE_TEST_SCALE + 2.0)
	relay._ready_seen = true
	relay._newest_ts = -1.0
	r.roulette_seconds_scale = 1.0
	var cursor_ok: bool = _slots_cursor_file() == str(seq_fresh)
	_report("roulette_stale", idle_before and live_dropped and held and replay_ok and freed and cursor_ok,
		"live_late_dropped=%s replay_held=%s old_dropped_fresh_played=%s freed=%s cursor=%s stale=%d runs=%d" % [
		live_dropped, held, replay_ok, freed, cursor_ok, r.roulette_stale - stale0, r.roulette_runs - runs0])


## "Roulette wheel widget" (config window, default on). Off hides a running
## wheel at once and skips new spins (no layer, no sound), which are still
## remembered (no replay once back on) and still advance the cursor.
func _test_roulette_disabled() -> void:
	_begin()
	var r: RSRoulette = RS.roulette
	var wc: RSWinConfig = RS.win_config
	var idle_before: bool = await _roulette_idle()
	var default_on: bool = RS.settings.roulette_widget_enabled and wc.ck_roulette_widget.button_pressed \
		and wc.ck_roulette_widget.get_parent() == wc.hb_slots.get_parent() \
		and wc.ck_roulette_widget.get_index() == wc.hb_slots.get_index() + 1
	r.roulette_seconds_scale = ROULETTE_TEST_SCALE
	_relay_frame("roulette", _roulette_body(11, "loss"))
	var was_running: bool = r.is_running() and _roulette_layers().size() == 1
	wc._on_ck_roulette_widget_toggled(false)
	var hidden_now: bool = RS.settings.roulette_widget_enabled == false and not r.is_running() \
		and _roulette_layers().is_empty() and not r.is_queued()
	var runs0: int = r.roulette_runs
	var suppressed0: int = r.roulette_suppressed
	var dup0: int = r.roulette_duplicates
	var sfx0: int = r.roulette_spin_sfx_plays
	var body := _roulette_body(12, "win")
	var seq := _relay_frame("roulette", body)
	await get_tree().process_frame
	var skipped: bool = r.roulette_suppressed == suppressed0 + 1 and r.roulette_runs == runs0 \
		and _roulette_layers().is_empty() and r.roulette_spin_sfx_plays == sfx0
	var cursor_ok: bool = RS.nivek_relay._last_seq == seq and _slots_cursor_file() == str(seq)
	wc._on_ck_roulette_widget_toggled(true)
	_relay_frame("roulette", body)
	await get_tree().process_frame
	var still_deduped: bool = r.roulette_duplicates == dup0 + 1 and r.roulette_runs == runs0 \
		and _roulette_layers().is_empty()
	var back_on: bool = RS.settings.roulette_widget_enabled == true
	var idle_after: bool = await _roulette_idle(1.0)
	r.roulette_seconds_scale = 1.0
	_report("roulette_disabled", idle_before and default_on and was_running and hidden_now and skipped and cursor_ok \
		and still_deduped and back_on and idle_after,
		"default_on=%s was_running=%s toggle_off_hides=%s new_spin_skipped=%s cursor=%s deduped_after_reenable=%s back_on=%s idle=%s" % [
		default_on, was_running, hidden_now, skipped, cursor_ok, still_deduped, back_on, idle_after])


## Payloads that break the contract spawn nothing, raise no error, are counted
## in roulette_invalid and still advance the cursor; a non-object payload is
## dropped by the relay itself. Fields that can be clamped are (roulette_parse):
## colour taken from the pocket, unknown bet_type -> "", negative amounts -> 0,
## "lose" -> "loss", numeric strings / whole floats accepted, text cut.
func _test_roulette_malformed() -> void:
	_begin()
	var r: RSRoulette = RS.roulette
	var idle_before: bool = await _roulette_idle()
	var runs0: int = r.roulette_runs
	var invalid0: int = r.roulette_invalid
	var cases: Array[Dictionary] = []
	var no_id := _roulette_body(4, "loss")
	no_id.erase("spin_id")
	cases.append(no_id)
	for bad_pocket: Variant in [37, -1, "x", 3.5, null, [4], {"n": 4}, 1.0e20]:
		var b := _roulette_body(4, "loss")
		b["pocket"] = bad_pocket
		cases.append(b)
	var no_pocket := _roulette_body(4, "loss")
	no_pocket.erase("pocket")
	cases.append(no_pocket)
	var bad_result := _roulette_body(4, "loss")
	bad_result["result"] = "maybe"
	cases.append(bad_result)
	var no_result := _roulette_body(4, "loss")
	no_result.erase("result")
	cases.append(no_result)
	cases.append({})
	for body in cases:
		_relay_frame("roulette", body)
	for raw: Variant in ["oops", [1, 2], 7, null]:
		_seq += 1
		var frame := {"type": "event", "event": {"seq": _seq, "kind": "roulette", "data": raw}}
		RS.nivek_relay._on_message(JSON.stringify(frame).to_utf8_buffer())
	await get_tree().process_frame
	var all_invalid: bool = r.roulette_invalid == invalid0 + cases.size()
	var nothing: bool = r.roulette_runs == runs0 and _roulette_layers().is_empty() and not r.is_queued()
	var cursor_ok: bool = RS.nivek_relay._last_seq == _seq and _slots_cursor_file() == str(_seq)

	var clamp_in := {"spin_id": "  clamp-1 ", "user": "x".repeat(60), "bet_type": "corner", "bet_value": "17",
		"pocket": "17", "color": "green", "result": "LOSE", "bet": -5, "payout": -1, "new_balance": "12",
		"unit_name": 3, "created_at": 42}
	var c := RSRoulette.roulette_parse(clamp_in)
	var clamp_ok: bool = not c.is_empty() and c["spin_id"] == "clamp-1" and c["pocket"] == 17 \
		and c["color"] == "black" and c["result"] == "loss" and c["bet_type"] == "" and c["bet"] == 0 \
		and c["payout"] == 0 and c["new_balance"] == 12 and str(c["user"]).length() <= RSRoulette.ROULETTE_TEXT_MAX \
		and c["unit_name"] == "3"
	var f := RSRoulette.roulette_parse({"spin_id": "clamp-2", "pocket": 0.0, "result": "win", "color": "red"})
	var float_ok: bool = not f.is_empty() and f["pocket"] == 0 and f["color"] == "green" and f["user"] == "" \
		and f["bet_type"] == "" and f["bet"] == 0 and f["created_at"] == ""
	var text_ok: bool = RSRoulette.bet_text("straight", "17", 10, "coins") == "10 coins on 17" \
		and RSRoulette.bet_text("red", "", 5, "coins") == "5 coins on red" \
		and RSRoulette.bet_text("", "", 5, "coins") == "5 coins" \
		and RSRoulette.bet_text("odd", "", 0, "coins") == "on odd"
	_report("roulette_malformed", idle_before and all_invalid and nothing and cursor_ok and clamp_ok and float_ok and text_ok,
		"invalid=%d/%d nothing_spawned=%s cursor=%s clamped=%s float_pocket=%s bet_text=%s" % [
		r.roulette_invalid - invalid0, cases.size(), nothing, cursor_ok, clamp_ok, float_ok, text_ok])


## Event kinds this overlay doesn't know (a newer nivek, or one merged before
## this overlay) are logged and skipped safely: no signal, no widget, no error,
## and the cursor still moves past them (live and replayed).
func _test_relay_unknown_kinds() -> void:
	_begin()
	var relay: RSNivekRelay = RS.nivek_relay
	var r: RSRoulette = RS.roulette
	var emits := [0]
	var count1 := func(_a: Variant) -> void: emits[0] += 1
	var count2 := func(_a: Variant, _b: Variant) -> void: emits[0] += 1
	var one_arg: Array[Signal] = [relay.cheered, relay.channel_points_redeemed, relay.power_up_redeemed, relay.extension_interaction,
		relay.followed]
	var two_args: Array[Signal] = [relay.roulette_spun, relay.slots_spun, relay.goal_updated, relay.goal_unlocked]
	for sig in one_arg:
		sig.connect(count1)
	for sig in two_args:
		sig.connect(count2)
	var roulette0: int = r.roulette_runs + r.roulette_invalid + r.roulette_duplicates
	var slots0: int = RS.slots.slots_runs + RS.slots.slots_invalid
	var kinds: Array = ["roulette_v2", "ROULETTE", "", "smoke_future_kind", 42, null, "slots_roulette"]
	var datas: Array = [{"pocket": 5, "spin_id": "u1"}, [1, 2, 3], "text", null, 3.5, {}, {"spin_id": "u2"}]
	var last := 0
	for i in kinds.size():
		_seq += 1
		var ev := {"seq": _seq, "kind": kinds[i], "data": datas[i]}
		relay._on_message(JSON.stringify({"type": "event", "event": ev}).to_utf8_buffer())
		last = _seq
	# One without data or kind at all, and a replayed unknown frame.
	_seq += 1
	relay._on_message(JSON.stringify({"type": "event", "event": {"seq": _seq}}).to_utf8_buffer())
	relay._ready_seen = false
	_seq += 1
	relay._on_message(JSON.stringify({"type": "event", "event": {"seq": _seq, "kind": "smoke_future_kind", "data": {}}}).to_utf8_buffer())
	relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())
	last = _seq
	await get_tree().process_frame
	for sig in one_arg:
		sig.disconnect(count1)
	for sig in two_args:
		sig.disconnect(count2)
	var silent: bool = emits[0] == 0 and r.roulette_runs + r.roulette_invalid + r.roulette_duplicates == roulette0 \
		and RS.slots.slots_runs + RS.slots.slots_invalid == slots0 \
		and _roulette_layers().is_empty() and _slots_layers().is_empty() \
		and relay._replayed_roulette.is_empty() and relay._replayed_slots.is_empty()
	var cursor_ok: bool = relay._last_seq == last and _slots_cursor_file() == str(last) and relay.is_ready()
	_report("relay_unknown_kinds", silent and cursor_ok, "emits=%d nothing_spawned=%s cursor=%s (sent %d, at %d)" % [
		emits[0], silent, cursor_ok, last, relay._last_seq])


func _gravity() -> float:
	var space: RID = RS.physic_scene.bodies.get_world_2d().space
	return PhysicsServer2D.area_get_param(space, PhysicsServer2D.AREA_PARAM_GRAVITY)


func _test_zero_g_start() -> bool:
	_begin()
	# The menu button uses the 30 s default; !zeroG 1 keeps the test short.
	RS.custom.zero_g("", null, PackedStringArray(["1"]))
	await _physics_frames(2)
	var g := _gravity()
	_report("cmd_zero_g", is_zero_approx(g), "gravity=%.1f right after !zeroG 1 (default %.1f)" % [g, RS.physic_scene.default_gravity])
	return is_zero_approx(g)


func _test_zero_g_restored() -> void:
	_begin()
	var target: float = RS.physic_scene.default_gravity
	var ok: bool = await _until(func(): return is_equal_approx(_gravity(), target), 8.0)
	_report("cmd_zero_g_restore", ok, "gravity=%.1f target=%.1f" % [_gravity(), target])


func _test_shake() -> void:
	_begin()
	var n := get_tree().get_nodes_in_group("editor_bodies").size()
	RS.custom.shake_bodies() # 10 impulses, 0.05 s apart
	await _wait(0.6)
	_report("cmd_shake", n > 0, "shook %d bodies" % n)


func _test_menu_laser() -> void:
	_begin()
	RS.btn_floating_menu._on_btn_laser_pressed()
	await _physics_frames(60)
	var ls = RS.physic_scene.laser_scene
	var valid: bool = is_instance_valid(ls)
	var sweeping: bool = valid and ls.is_physics_processing() and not is_zero_approx(ls.rotation)
	RS.custom.laser() # re-trigger mid-sweep must reuse the same emitter
	await _physics_frames(5)
	var same: bool = valid and RS.physic_scene.laser_scene == ls
	_report("menu_laser", valid and sweeping and same, "emitter=%s sweeping=%s rotation=%.2f retrigger_reuses=%s destroyed=%d" % [
		valid, sweeping, ls.rotation if valid else 0.0, same, ls.obj_destroyed_counter if valid else -1])


func _test_reward_grenade() -> void:
	_begin()
	var before: int = RS.physic_scene.current_granades.size()
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Granades!"))
	var ok: bool = await _until(func(): return RS.physic_scene.current_granades.size() > before, 2.0)
	_report("reward_grenade", ok, "grenades %d -> %d" % [before, RS.physic_scene.current_granades.size()])


func _test_menu_grenade() -> void:
	_begin()
	RS.btn_floating_menu._on_btn_granade_pressed()
	await get_tree().process_frame
	var spawned: bool = not RS.physic_scene.current_granades.is_empty()
	var g: RigidBody2D = RS.physic_scene.current_granades.back() if spawned else null
	# 4 s fuse, then boom sfx (~2 s), then freed.
	var detonated: bool = spawned and await _until(func(): return not is_instance_valid(g) or g.is_detonated, 6.0)
	var cleared: bool = await _until(func(): return RS.physic_scene.current_granades.is_empty(), 6.0)
	_report("menu_grenade", spawned and detonated and cleared, "spawned=%s detonated=%s all_freed=%s left=%d" % [
		spawned, detonated, cleared, RS.physic_scene.current_granades.size()])


func _jumpscare_visible() -> bool:
	return RS.custom.jumpscare_image.get_parent().visible


func _test_jumpscare(feature: String, kind: String, data: Dictionary) -> void:
	_begin()
	_relay_frame(kind, data)
	var shown: bool = await _until(_jumpscare_visible, 1.0)
	var has_tex: bool = RS.custom.jumpscare_image.texture != null and RS.custom.jumpscare_sfx.stream != null
	var hidden: bool = await _until(func(): return not _jumpscare_visible(), 2.5)
	var sfx_stopped: bool = not RS.custom.jumpscare_sfx.playing
	_report(feature, shown and has_tex and hidden and sfx_stopped, "shown=%s assets=%s hidden_after=%s sfx_stopped=%s" % [shown, has_tex, hidden, sfx_stopped])


func _test_jumpscare_power_up() -> void:
	await _test_jumpscare("relay_power_up_jumpscare", "power_up", {"power_up_id": "smoke", "power_up_title": "jumpscare", "bits": 1, "user_login": SMOKE_USER})


func _test_jumpscare_extension() -> void:
	await _test_jumpscare("relay_extension_jumpscare_woman", "extension", {"product_sku": "jumpscare_woman", "bits": 1, "user_login": SMOKE_USER})


## Polls the jumpscare layer every frame until it is hidden and `q` is idle (or
## `timeout_s`). Returns shows/hides (count of visible edges), min_gap_s (the
## shortest hide -> next show, 99 if none), sfx_at_hide (the scream was still
## playing when the face hid) and alternating (show, hide, show, ... in order).
func _jumpscare_timeline(q: RSEffects.Queue, timeout_s: float) -> Dictionary:
	var sfx: AudioStreamPlayer = RS.custom.jumpscare_sfx
	var show_ms: Array[int] = []
	var hide_ms: Array[int] = []
	var sfx_at_hide := false
	var was: bool = _jumpscare_visible()
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		var vis: bool = _jumpscare_visible()
		if vis and not was:
			show_ms.append(Time.get_ticks_msec())
		elif was and not vis:
			hide_ms.append(Time.get_ticks_msec())
			sfx_at_hide = sfx_at_hide or sfx.playing
		was = vis
		if not vis and not q.is_busy():
			break
		await get_tree().process_frame
	var min_gap_s := 99.0
	var alternating: bool = show_ms.size() == hide_ms.size()
	for i in show_ms.size():
		if i < hide_ms.size() and hide_ms[i] < show_ms[i]:
			alternating = false
		if i + 1 < show_ms.size() and i < hide_ms.size():
			if show_ms[i + 1] < hide_ms[i]:
				alternating = false
			min_gap_s = minf(min_gap_s, (show_ms[i + 1] - hide_ms[i]) / 1000.0)
	return {"shows": show_ms.size(), "hides": hide_ms.size(), "min_gap_s": min_gap_s,
		"sfx_at_hide": sfx_at_hide, "alternating": alternating}


## Paid jumpscares (power-up "jumpscare", SKU "jumpscare_woman") share
## RS.custom.jumpscare_queue: one sent while another shows waits and plays after
## it hides, at least RSCustom.JUMPSCARE_GAP_S later, never overlapping. A burst
## past JUMPSCARE_QUEUE_CAP drops nothing (paid): every scare queues
## (jumpscare_queue.over_cap counts the ones past the cap) and plays. Shows are
## shortened to 0.2 s with RS.custom.jumpscare_seconds_override; the gap is the
## real one.
func _test_paid_jumpscare_queue() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var q: RSEffects.Queue = c.jumpscare_queue
	var idle: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 3.0)
	var pu_e: RSEffects.Entry = c.power_up_effects.find("jumpscare")
	var sku_e: RSEffects.Entry = c.extension_effects.find("jumpscare_woman")
	var setup: bool = pu_e.queue == q and sku_e.queue == q and pu_e.paid and sku_e.paid \
		and pu_e.max_age_s == 0.0 and sku_e.max_age_s == 0.0
	c.jumpscare_seconds_override = 0.2
	var runs0: int = q.runs
	var dropped0: int = q.dropped
	var over0: int = q.over_cap
	var pu := {"power_up_id": "smoke", "power_up_title": "jumpscare", "bits": 1, "user_login": SMOKE_USER}
	var sku := {"product_sku": "jumpscare_woman", "bits": 1, "user_login": SMOKE_USER}

	# Back to back: power-up, then SKU (different ids). The SKU waits.
	_relay_frame("power_up", pu, "", "smoke-js-1")
	_relay_frame("extension", sku, "", "smoke-js-2")
	var second_waits: bool = q.is_busy() and q.waiting_count() == 1
	var pair: Dictionary = await _jumpscare_timeline(q, 4.0)
	var pair_ok: bool = second_waits and pair["shows"] == 2 and pair["hides"] == 2 and pair["alternating"] \
		and pair["min_gap_s"] >= RSCustom.JUMPSCARE_GAP_S and not pair["sfx_at_hide"] \
		and q.runs - runs0 == 2 and q.dropped == dropped0

	# Burst of cap + 2, alternating kinds: one runs, cap + 1 wait (one past the
	# cap, kept because paid), none dropped, all play.
	var burst_n: int = RSCustom.JUMPSCARE_QUEUE_CAP + 2
	for i in burst_n:
		if i % 2 == 0:
			_relay_frame("power_up", pu, "", "smoke-js-b%d" % i)
		else:
			_relay_frame("extension", sku, "", "smoke-js-b%d" % i)
	var kept_all: bool = q.waiting_count() == burst_n - 1 and q.dropped == dropped0 and q.over_cap - over0 == 1
	var burst: Dictionary = await _jumpscare_timeline(q, burst_n * 1.0 + 2.0)
	var burst_ok: bool = kept_all and burst["shows"] == burst_n and burst["alternating"] \
		and burst["min_gap_s"] >= RSCustom.JUMPSCARE_GAP_S and not burst["sfx_at_hide"] \
		and q.runs - runs0 == 2 + burst_n and q.dropped == dropped0
	c.jumpscare_seconds_override = 0.0
	var done: bool = not q.is_busy() and not _jumpscare_visible() and not c.jumpscare_sfx.playing

	_report("paid_jumpscare_queue", idle and setup and pair_ok and burst_ok and done,
		"shared_queue=%s pair: second_waited=%s shows=%d gap=%.2fs (min %.2f) | burst %d: none_dropped=%s shows=%d gap=%.2fs | runs=%d dropped=%d over_cap=%d idle_after=%s" % [
		setup, second_waits, pair["shows"], pair["min_gap_s"], RSCustom.JUMPSCARE_GAP_S, burst_n, kept_all,
		burst["shows"], burst["min_gap_s"], q.runs - runs0, q.dropped - dropped0, q.over_cap - over0, done])


## RSEffects.Entry.cooldown_s, enforced in RSEffects.run: every shipped entry
## has cooldown 0. A probe entry (cooldown 1 s) on a fresh non-paid table (paid
## entries refuse a cooldown, see paid_cooldown_refused) runs, a trigger inside
## the window is skipped (cooldown_skips + 1, RunResult ON_COOLDOWN), skipped
## triggers don't extend the window (it is measured from the accepted start),
## and the next trigger after it runs and starts a new window.
func _test_effect_cooldown() -> void:
	_begin()
	var c: RSCustom = RS.custom
	const PROBE := "smoke_cooldown_probe"
	var defaults_zero: bool = c._cheer_effect.cooldown_s == 0.0
	for t: RSEffects in [c.reward_effects, c.kevin_reward_effects, c.power_up_effects, c.extension_effects]:
		for k in t.keys():
			defaults_zero = defaults_zero and t.find(k).cooldown_s == 0.0
	var runs := [0]
	var tbl := RSEffects.new(RSEffects.GATE_NONE, false)
	tbl.add(PROBE, func(_u, _d): runs[0] += 1)
	var e: RSEffects.Entry = tbl.find(PROBE)
	e.cooldown_s = 1.0
	var d := _probe_data(1)
	var ran: RSEffects.RunResult = RSEffects.RunResult.STARTED
	var skip: RSEffects.RunResult = RSEffects.RunResult.ON_COOLDOWN

	var r1: RSEffects.RunResult = RSEffects.run(e, null, d) # t=0: runs
	var r2: RSEffects.RunResult = RSEffects.run(e, null, d) # inside: skipped
	var first: bool = runs[0] == 1 and e.cooldown_skips == 1 and e.cooldown_s == 1.0 and r1 == ran and r2 == skip
	await _wait(0.4)
	var r3: RSEffects.RunResult = RSEffects.run(e, null, d) # t>=0.4: skipped
	var inside: bool = runs[0] == 1 and e.cooldown_skips == 2 and r3 == skip
	await _wait(0.7)
	var r4: RSEffects.RunResult = RSEffects.run(e, null, d) # t>=1.1 (0.7 after the last skip): runs
	var after: bool = runs[0] == 2 and e.cooldown_skips == 2 and r4 == ran
	var r5: RSEffects.RunResult = RSEffects.run(e, null, d) # right after the new start: skipped
	var rearmed: bool = runs[0] == 2 and e.cooldown_skips == 3 and r5 == skip

	_report("effect_cooldown", defaults_zero and first and inside and after and rearmed,
		"shipped_cooldowns_zero=%s run_then_skip=%s skip_at_0.4s=%s runs_after_window=%s new_window=%s runs=%d skips=%d" % [
		defaults_zero, first, inside, after, rearmed, runs[0], e.cooldown_skips])


func _probe_data(n: int) -> RSTwitchEventData:
	var d := RSTwitchEventData.new()
	d.bits = n
	return d


## The opt-in FIFO policy (RSEffects.Queue + use_queue), on probe tables that
## are not wired to any handler. Cosmetic entry, cap 2, max_age_s 0.5: four
## triggers -> the first runs, two wait, the fourth is dropped; they run one at
## a time in order. With 0.8 s runs a waiting trigger goes stale and is skipped.
## Paid entry: max_age_s is refused (stays 0, one "max_age_s refused" error per
## attempt, consumed here) and a trigger that waits 0.8 s still runs.
func _test_effect_fifo_policy() -> void:
	_begin()
	var order: Array = []
	var hold := [0.1]
	var concurrent := [0, 0] # [now, max]
	var fx := func(_u, d: RSTwitchEventData) -> void:
		concurrent[0] += 1
		concurrent[1] = maxi(concurrent[1], concurrent[0])
		order.append(d.bits)
		await _wait(hold[0])
		concurrent[0] -= 1

	var cosmetic := RSEffects.new()
	cosmetic.add("smoke_fifo_cosmetic", fx)
	var q := RSEffects.Queue.new("smoke_fifo", 2)
	var queued: bool = cosmetic.use_queue("smoke_fifo_cosmetic", q, 0.5)
	var e: RSEffects.Entry = cosmetic.find("smoke_fifo_cosmetic")
	var cosmetic_setup: bool = queued and e.queue == q and not e.paid and e.max_age_s == 0.5

	for i: int in [1, 2, 3, 4]:
		RSEffects.run(e, null, _probe_data(i))
	var capped: bool = q.waiting_count() == 2 and q.dropped == 1
	var drained: bool = await _until(func(): return not q.is_busy(), 3.0)
	var in_order: bool = drained and order == [1, 2, 3] and q.runs == 3 and q.stale == 0

	hold[0] = 0.8
	RSEffects.run(e, null, _probe_data(5))
	RSEffects.run(e, null, _probe_data(6)) # waits ~0.8 s > 0.5 s: stale
	var drained2: bool = await _until(func(): return not q.is_busy(), 3.0)
	var stale_ok: bool = drained2 and order == [1, 2, 3, 5] and q.stale == 1 and q.runs == 4

	# Paid entry: the age skip is refused both through use_queue and directly.
	var paid_tbl := RSEffects.new(RSEffects.GATE_NONE, true)
	paid_tbl.add("smoke_fifo_paid", fx)
	var pq := RSEffects.Queue.new("smoke_fifo_paid", 2)
	var errs_before: PackedStringArray = _logger.take()
	var paid_queued: bool = paid_tbl.use_queue("smoke_fifo_paid", pq, 0.5)
	var pe: RSEffects.Entry = paid_tbl.find("smoke_fifo_paid")
	pe.max_age_s = 0.5
	var unexpected: PackedStringArray = errs_before
	for m in _logger.take():
		if not m.contains("max_age_s refused"):
			unexpected.append(m)
	var refused: bool = paid_queued and pe.paid and pe.queue == pq and pe.max_age_s == 0.0
	RSEffects.run(pe, null, _probe_data(7))
	RSEffects.run(pe, null, _probe_data(8)) # waits ~0.8 s: still runs
	var drained3: bool = await _until(func(): return not pq.is_busy(), 3.0)
	var paid_ok: bool = drained3 and order == [1, 2, 3, 5, 7, 8] and pq.stale == 0 and pq.runs == 2
	var one_at_a_time: bool = concurrent[1] == 1

	var ok: bool = cosmetic_setup and capped and in_order and stale_ok and refused and paid_ok \
		and one_at_a_time and unexpected.is_empty()
	var detail := "cosmetic_setup=%s capped=%s (dropped %d) in_order=%s stale_skipped=%s paid_age_refused=%s paid_never_stale=%s one_at_a_time=%s order=%s" % [
		cosmetic_setup, capped, q.dropped, in_order, stale_ok, refused, paid_ok, one_at_a_time, order]
	if not unexpected.is_empty():
		detail += " | unexpected error: %s" % unexpected[0]
	_report("effect_fifo_policy", ok, detail)


## Paid jumpscares past RSCustom.JUMPSCARE_QUEUE_CAP are never dropped: a burst
## of cap + 2 power-ups (one runs, cap + 1 wait) leaves jumpscare_queue.dropped
## and RS.custom.paid_released unchanged, counts one in jumpscare_queue.over_cap,
## keeps every id in paid_seen, and every scare plays. A re-send of the last one
## afterwards is a duplicate (paid_duplicates + 1) and plays nothing. Shows are
## shortened to 0.2 s.
func _test_paid_over_cap_kept() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var q: RSEffects.Queue = c.jumpscare_queue
	var idle: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 3.0)
	c.jumpscare_seconds_override = 0.2
	var dropped0: int = q.dropped
	var over0: int = q.over_cap
	var released0: int = c.paid_released
	var dup0: int = c.paid_duplicates
	var runs0: int = q.runs
	var pu := {"power_up_id": "smoke", "power_up_title": "jumpscare", "bits": 1,
		"user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}

	var n: int = RSCustom.JUMPSCARE_QUEUE_CAP + 2
	for i in n:
		_relay_frame("power_up", pu, "", "smoke-overcap-%d" % i)
	var last_id := "smoke-overcap-%d" % (n - 1)
	var queued_all: bool = q.waiting_count() == n - 1 and q.dropped == dropped0 \
		and q.over_cap - over0 == 1 and c.paid_released == released0
	var kept := true
	for i in n:
		kept = kept and c.paid_seen.has("power_up:smoke-overcap-%d" % i)
	var drained: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), n * 1.0 + 2.0)
	var all_played: bool = drained and q.runs - runs0 == n

	# Re-sending the last (past-cap) purchase is a duplicate: nothing plays.
	_relay_frame("power_up", pu, "", last_id)
	var dup_after: bool = c.paid_duplicates - dup0 == 1 and not q.is_busy() and q.runs - runs0 == n
	c.jumpscare_seconds_override = 0.0

	_report("paid_over_cap_kept", idle and queued_all and kept and all_played and dup_after,
		"queued_all=%s (waiting %d, over_cap +%d, dropped +%d, released +%d) ids_kept=%s all_played=%s (runs +%d of %d) resend_dup=%s" % [
		queued_all, q.waiting_count(), q.over_cap - over0, q.dropped - dropped0, c.paid_released - released0,
		kept, all_played, q.runs - runs0, n, dup_after])


## RSPaidLedger.read_file / write_file with temp paths in the throwaway data
## dir. Reads: missing -> empty; garbage, truncated JSON or a non-object main ->
## empty (warning, no error); a valid main -> its content; a complete tmp next
## to the main -> the tmp (newest write); a truncated tmp -> the main; malformed
## parts are dropped by normalise (non-string ids, items without table / key /
## event). Writes: the file parses back to the same ledger, no tmp is left, a
## second write over the existing file works (the path that needs
## remove-then-rename on Windows). An event survives the JSON round trip
## (RSTwitchEventData.to_persist_dict / from_persist_dict: ints stay ints, comes
## back with relay_replay set).
func _test_paid_ledger_file() -> void:
	_begin()
	var main_p := "user://smoke_paid_ledger_file.json"
	var tmp_p := "user://smoke_paid_ledger_file.json.tmp"
	var good := {"version": 1, "seen": {"paid": ["power_up:a", "extension:b"], "cheer": ["cheer:c"]},
		"pending": [{"table": "power_up", "key": "jumpscare", "event": {"relay_event_id": "a"}}]}
	var good_text := JSON.stringify(good)
	var cases: Array[String] = []
	var check := func(label: String, main_text: Variant, tmp_text: Variant, want_paid: Array, want_pending: int) -> void:
		_remove_test_file(main_p)
		_remove_test_file(tmp_p)
		# Corrupt cases move the main aside (paid_ledger_bad_preserved checks that).
		_remove_paid_bad_files(main_p)
		if main_text != null:
			_write_test_file(main_p, str(main_text))
		if tmp_text != null:
			_write_test_file(tmp_p, str(tmp_text))
		var got: Dictionary = RSPaidLedger.read_file(main_p, tmp_p)
		if got["seen"]["paid"] != want_paid or (got["pending"] as Array).size() != want_pending:
			cases.append("%s=%s" % [label, JSON.stringify(got)])
	var tmp_newer := JSON.stringify({"seen": {"paid": ["power_up:new"]}})
	check.call("missing", null, null, [], 0)
	check.call("garbage", "not json {", null, [], 0)
	check.call("truncated", good_text.left(good_text.length() - 5), null, [], 0)
	check.call("not_object", "[1, 2]", null, [], 0)
	check.call("valid", good_text, null, ["power_up:a", "extension:b"], 1)
	check.call("tmp_complete_wins", good_text, tmp_newer, ["power_up:new"], 0)
	check.call("tmp_truncated_ignored", good_text, tmp_newer.left(10), ["power_up:a", "extension:b"], 1)
	check.call("tmp_only", null, good_text, ["power_up:a", "extension:b"], 1)
	check.call("malformed_parts", JSON.stringify({"seen": {"paid": ["ok", 7, "", null], "cheer": "x"},
		"pending": [{"table": "power_up"}, 3, {"table": "power_up", "key": "k", "event": {}}]}), null, ["ok"], 1)
	var reads_ok: bool = cases.is_empty()

	_remove_test_file(main_p)
	_remove_test_file(tmp_p)
	_remove_paid_bad_files(main_p)
	var first: bool = RSPaidLedger.write_file(main_p, tmp_p, good) == OK and not FileAccess.file_exists(tmp_p) \
		and RSPaidLedger.read_file(main_p, tmp_p)["seen"]["paid"] == ["power_up:a", "extension:b"]
	var second_ledger := RSPaidLedger.empty()
	second_ledger["seen"]["cheer"] = ["cheer:z"]
	var second: bool = RSPaidLedger.write_file(main_p, tmp_p, second_ledger) == OK and not FileAccess.file_exists(tmp_p) \
		and RSPaidLedger.read_file(main_p, tmp_p)["seen"]["cheer"] == ["cheer:z"] \
		and (RSPaidLedger.read_file(main_p, tmp_p)["pending"] as Array).is_empty()
	_remove_test_file(main_p)
	_remove_test_file(tmp_p)

	var src := RSTwitchEventData.create_from_event_body("channel.custom_power_up_redemption.add",
		{"power_up_id": "p1", "power_up_title": "jumpscare", "bits": 50, "user_id": "123456789",
		"user_login": SMOKE_USER, "user_name": "RsoSmokeUser"})
	src.relay_event_id = "smoke-ledger-ev"
	src.relay_seq = 4242
	src.relay_ts = 1700000000.5
	var parsed: Variant = JSON.parse_string(JSON.stringify(src.to_persist_dict()))
	var back := RSTwitchEventData.from_persist_dict(parsed)
	var event_ok: bool = back.type == src.type and back.power_up_title == "jumpscare" and back.bits == 50 \
		and typeof(back.bits) == TYPE_INT and back.user_id == 123456789 and back.username == SMOKE_USER \
		and back.display_name == "RsoSmokeUser" and back.relay_event_id == "smoke-ledger-ev" \
		and back.relay_seq == 4242 and is_equal_approx(back.relay_ts, 1700000000.5) and back.relay_replay \
		and not src.relay_replay
	var bad_types := RSTwitchEventData.from_persist_dict({"bits": "lots", "username": 5, "nope": 1})
	var bad_ok: bool = bad_types.bits == 0 and bad_types.username == ""

	_report("paid_ledger_file", reads_ok and first and second and event_ok and bad_ok,
		"reads=%s write=%s rewrite_existing=%s event_round_trip=%s wrong_types_default=%s" % [
		"ok" if reads_ok else ",".join(cases), first, second, event_ok, bad_ok])


## RSPaidLedger.read_file keeps an unreadable main file instead of letting the
## next save write over it (temp paths in the throwaway data dir):
## - corrupt main, no tmp: reads empty, the main is renamed to <main>.bad with
##   its bytes unchanged; a following write_file makes a new valid main and
##   leaves the .bad alone;
## - a second corrupt main: renamed to <main>.bad.1, <main>.bad not overwritten;
## - corrupt main + truncated tmp: the main is still renamed (<main>.bad.2);
## - corrupt main + complete tmp: the tmp is used, nothing is renamed;
## - missing main, or a valid main: nothing is renamed;
## - a main that exists but can't be opened (Linux/macOS only: permissions set
##   to 0; skipped on Windows or when the open still works, e.g. as root): moved
##   to the next free name with its bytes intact.
func _test_paid_ledger_bad_preserved() -> void:
	_begin()
	var main_p := "user://smoke_paid_ledger_bad.json"
	var tmp_p := "user://smoke_paid_ledger_bad.json.tmp"
	var bad0 := main_p + ".bad"
	var bad1 := main_p + ".bad.1"
	var bad2 := main_p + ".bad.2"
	var bad3 := main_p + ".bad.3"
	_remove_test_file(main_p)
	_remove_test_file(tmp_p)
	_remove_paid_bad_files(main_p)
	var good := {"version": 1, "seen": {"paid": ["power_up:keep"], "cheer": []}, "pending": []}
	var good_text := JSON.stringify(good)
	var bad: Array[String] = []

	# Corrupt main, no tmp: moved to .bad, bytes unchanged.
	const CORRUPT_A := "{\"seen\": {\"paid\": [\"power_up:a\""
	_write_test_file(main_p, CORRUPT_A)
	var got: Dictionary = RSPaidLedger.read_file(main_p, tmp_p)
	if not (got["seen"]["paid"] as Array).is_empty() or FileAccess.file_exists(main_p) \
			or _read_test_file(bad0) != CORRUPT_A:
		bad.append("first_corrupt main_left=%s bad=%s" % [FileAccess.file_exists(main_p), _read_test_file(bad0)])
	# The later save writes a new main and leaves the .bad alone.
	if RSPaidLedger.write_file(main_p, tmp_p, good) != OK \
			or RSPaidLedger.read_file(main_p, tmp_p)["seen"]["paid"] != ["power_up:keep"] \
			or _read_test_file(bad0) != CORRUPT_A or FileAccess.file_exists(bad1):
		bad.append("save_after_keep bad=%s bad1=%s" % [_read_test_file(bad0), FileAccess.file_exists(bad1)])

	# A second corrupt main: .bad exists, so .bad.1; .bad untouched.
	const CORRUPT_B := "[1, 2]"
	_write_test_file(main_p, CORRUPT_B)
	RSPaidLedger.read_file(main_p, tmp_p)
	if FileAccess.file_exists(main_p) or _read_test_file(bad1) != CORRUPT_B or _read_test_file(bad0) != CORRUPT_A:
		bad.append("second_corrupt bad=%s bad1=%s" % [_read_test_file(bad0), _read_test_file(bad1)])

	# Corrupt main + truncated tmp: the tmp isn't used, so the main is kept as .bad.2.
	const CORRUPT_C := "not json {"
	_write_test_file(main_p, CORRUPT_C)
	_write_test_file(tmp_p, good_text.left(10))
	RSPaidLedger.read_file(main_p, tmp_p)
	if FileAccess.file_exists(main_p) or _read_test_file(bad2) != CORRUPT_C:
		bad.append("truncated_tmp bad2=%s" % _read_test_file(bad2))
	_remove_test_file(tmp_p)

	# Corrupt main + complete tmp: the tmp wins, nothing is renamed.
	_write_test_file(main_p, CORRUPT_C)
	_write_test_file(tmp_p, good_text)
	got = RSPaidLedger.read_file(main_p, tmp_p)
	if got["seen"]["paid"] != ["power_up:keep"] or _read_test_file(main_p) != CORRUPT_C or FileAccess.file_exists(bad3):
		bad.append("complete_tmp paid=%s main=%s bad3=%s" % [got["seen"]["paid"], _read_test_file(main_p), FileAccess.file_exists(bad3)])
	_remove_test_file(tmp_p)

	# Missing main, then a valid main: nothing is renamed or created.
	_remove_test_file(main_p)
	RSPaidLedger.read_file(main_p, tmp_p)
	if FileAccess.file_exists(main_p) or FileAccess.file_exists(bad3):
		bad.append("missing main=%s bad3=%s" % [FileAccess.file_exists(main_p), FileAccess.file_exists(bad3)])
	_write_test_file(main_p, good_text)
	got = RSPaidLedger.read_file(main_p, tmp_p)
	if got["seen"]["paid"] != ["power_up:keep"] or _read_test_file(main_p) != good_text or FileAccess.file_exists(bad3):
		bad.append("valid main=%s bad3=%s" % [_read_test_file(main_p), FileAccess.file_exists(bad3)])

	# Exists but can't be opened: renamed to the next free name (.bad.3).
	var unopenable := "skipped (Windows)"
	if OS.get_name() != "Windows":
		var locked_text := "{\"seen\": {\"paid\": [\"power_up:locked\"]}}"
		_write_test_file(main_p, locked_text)
		FileAccess.set_unix_permissions(main_p, 0)
		if FileAccess.open(main_p, FileAccess.READ) != null:
			unopenable = "skipped (file still opens)"
			FileAccess.set_unix_permissions(main_p, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
		else:
			got = RSPaidLedger.read_file(main_p, tmp_p)
			var moved: bool = not FileAccess.file_exists(main_p) and FileAccess.file_exists(bad3)
			if moved:
				FileAccess.set_unix_permissions(bad3, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
			else:
				FileAccess.set_unix_permissions(main_p, FileAccess.UNIX_READ_OWNER | FileAccess.UNIX_WRITE_OWNER)
			var kept_ok: bool = moved and _read_test_file(bad3) == locked_text and (got["seen"]["paid"] as Array).is_empty()
			unopenable = "ok" if kept_ok else "moved=%s bad3=%s" % [moved, _read_test_file(bad3)]
			if not kept_ok:
				bad.append("unopenable " + unopenable)

	_remove_test_file(main_p)
	_remove_test_file(tmp_p)
	_remove_paid_bad_files(main_p)
	_report("paid_ledger_bad_preserved", bad.is_empty(), "%s unopenable=%s" % [
		"cases=ok" if bad.is_empty() else "failed=[%s]" % "; ".join(bad), unopenable])


## #93 low: an unreadable paid ledger that can't be moved aside (here: every
## free .bad name, .bad and .bad.1 .. .bad.99, is taken) must not be replaced
## by the next save, or its saved ids would be lost. read_file returns an
## empty ledger with "save_blocked"; a fresh RSCustom loading it writes
## nothing all session (paid_ledger_saves_blocked counts the skipped writes,
## also the one right after a new id is recorded), so the file keeps its
## bytes. A readable file, or one that could be moved aside, has no
## "save_blocked".
func _test_paid_ledger_save_blocked() -> void:
	_begin()
	var main_p := "user://smoke_paid_ledger_blocked.json"
	var tmp_p := "user://smoke_paid_ledger_blocked.json.tmp"
	_remove_test_file(main_p)
	_remove_test_file(tmp_p)
	var bad_names: Array[String] = [main_p + RSPaidLedger.BAD_SUFFIX]
	for i in range(1, RSPaidLedger.BAD_MAX_INDEX + 1):
		bad_names.append("%s%s.%d" % [main_p, RSPaidLedger.BAD_SUFFIX, i])
	for path: String in bad_names:
		_write_test_file(path, "taken")
	const CORRUPT := "{\"seen\": {\"paid\": [\"power_up:keep-me\""
	_write_test_file(main_p, CORRUPT)
	var got: Dictionary = RSPaidLedger.read_file(main_p, tmp_p)
	var flagged: bool = got.get("save_blocked", false) == true and (got["seen"]["paid"] as Array).is_empty() \
		and _read_test_file(main_p) == CORRUPT
	var c2 := RSCustom.new()
	c2.paid_ledger_path = main_p
	c2.paid_ledger_tmp_path = tmp_p
	c2._load_paid_ledger()
	var d := RSTwitchEventData.create_from_event_body("channel.cheer", {"user_login": SMOKE_USER, "user_name": "RsoSmokeUser",
		"is_anonymous": false, "message": "x", "bits": 1})
	d.relay_event_id = "smoke-ledger-blocked"
	var recorded: bool = not c2._paid_duplicate("cheer", d) and c2.cheer_seen.has("cheer:smoke-ledger-blocked")
	var blocked: bool = c2._paid_ledger_save_blocked and c2.paid_ledger_saves == 0 \
		and c2.paid_ledger_saves_blocked >= 2 and _read_test_file(main_p) == CORRUPT \
		and not FileAccess.file_exists(tmp_p)
	var saves_seen: int = c2.paid_ledger_saves
	var blocked_seen: int = c2.paid_ledger_saves_blocked
	c2.free()
	for path: String in bad_names:
		_remove_test_file(path)
	# With a free .bad name the file is moved aside and saving stays on.
	var movable: Dictionary = RSPaidLedger.read_file(main_p, tmp_p)
	var moved_ok: bool = not movable.has("save_blocked") and not FileAccess.file_exists(main_p) \
		and _read_test_file(main_p + RSPaidLedger.BAD_SUFFIX) == CORRUPT
	_remove_test_file(main_p + RSPaidLedger.BAD_SUFFIX)
	RSPaidLedger.write_file(main_p, tmp_p, RSPaidLedger.empty())
	var readable_ok: bool = not RSPaidLedger.read_file(main_p, tmp_p).has("save_blocked")
	_remove_test_file(main_p)
	_remove_test_file(tmp_p)
	_report("paid_ledger_save_blocked", flagged and recorded and blocked and moved_ok and readable_ok,
		"flagged=%s id_recorded_in_memory=%s no_write(saves=%d blocked=%d file_unchanged=%s) moved_aside_unblocked=%s readable_unblocked=%s" % [
		flagged, recorded, saves_seen, blocked_seen, blocked, moved_ok, readable_ok])


## Removes <main>.bad and <main>.bad.1 .. .bad.9 left by RSPaidLedger.preserve_bad_file.
func _remove_paid_bad_files(main_path: String) -> void:
	_remove_test_file(main_path + RSPaidLedger.BAD_SUFFIX)
	for i in range(1, 10):
		_remove_test_file("%s%s.%d" % [main_path, RSPaidLedger.BAD_SUFFIX, i])


## The paid ledger across a simulated crash/restart (RS.custom pointed at temp
## ledger paths for this check only). Gap 1: a power-up's id is in the ledger
## file when its effect starts (a probe entry reads the file from inside its run)
## and a cheer's id right after on_cheered; a fresh RSCustom loading that file
## (as after a crash before the relay cursor was saved) skips the same events as
## duplicates and runs nothing. Gap 3: with one scare showing and two waiting,
## the file lists exactly the two waiting ones (table, key, event id, in order);
## once the queue drains it lists none. A fresh RSCustom loading the saved list
## restores both into its jumpscare_queue (paid_restored 2; its scare entries
## swapped for a probe so nothing shows) in their old order, with relay_replay
## set; the first starts at once and the file then lists only the second, then
## none; a re-send of a restored id is a duplicate. A corrupt ledger loads as
## empty and is rewritten valid.
func _test_paid_ledger_restart() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var q: RSEffects.Queue = c.jumpscare_queue
	# Also past the gap, so the first scare below starts at once (not pending).
	var idle: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible() \
		and q.gap_left_s() <= 0.0, 3.0)
	var saved_paths := [c.paid_ledger_path, c.paid_ledger_tmp_path]
	var main_p := "user://smoke_paid_ledger.json"
	var tmp_p := "user://smoke_paid_ledger.json.tmp"
	_remove_test_file(main_p)
	_remove_test_file(tmp_p)
	c.paid_ledger_path = main_p
	c.paid_ledger_tmp_path = tmp_p
	var ledger_now := func() -> Dictionary: return RSPaidLedger.read_file(main_p, tmp_p)

	# Gap 1: the id is on disk before the effect runs.
	const PROBE := "smoke_ledger_probe"
	var probe_runs := [0]
	var saved_at_run := [false]
	var probe := func(_u, _d) -> void:
		probe_runs[0] += 1
		var on_disk: Dictionary = ledger_now.call()
		saved_at_run[0] = (on_disk["seen"]["paid"] as Array).has("power_up:smoke-ledger-pu")
	c.power_up_effects.add(PROBE, probe, false, RSEffects.GATE_NONE)
	var pu := {"power_up_id": "smoke", "power_up_title": PROBE, "bits": 1, "user_login": SMOKE_USER}
	_relay_frame("power_up", pu, "", "smoke-ledger-pu")
	var cheer_d := RSTwitchEventData.create_from_event_body("channel.cheer",
		{"user_login": SMOKE_USER, "is_anonymous": true, "bits": 100, "message": "smoke"})
	cheer_d.relay_event_id = "smoke-ledger-cheer"
	c.on_cheered(cheer_d)
	var after_cheer: Dictionary = ledger_now.call()
	var cheer_saved: bool = (after_cheer["seen"]["cheer"] as Array).has("cheer:smoke-ledger-cheer")
	var saved_first: bool = probe_runs[0] == 1 and saved_at_run[0] and cheer_saved

	# Restart: a fresh RSCustom reading the same file skips both re-deliveries.
	var c2 := RSCustom.new()
	c2.paid_ledger_path = main_p
	c2.paid_ledger_tmp_path = tmp_p
	c2._build_effects()
	var probe2 := func(_u, _d) -> void:
		probe_runs[0] += 1
	c2.power_up_effects.add(PROBE, probe2, false, RSEffects.GATE_NONE)
	c2._load_paid_ledger()
	var again := RSTwitchEventData.create_from_event_body("channel.custom_power_up_redemption.add", pu)
	again.relay_event_id = "smoke-ledger-pu"
	c2.on_power_up(again)
	var cheer_again := RSTwitchEventData.create_from_event_body("channel.cheer",
		{"user_login": SMOKE_USER, "is_anonymous": true, "bits": 100, "message": "smoke"})
	cheer_again.relay_event_id = "smoke-ledger-cheer"
	c2.on_cheered(cheer_again)
	var redelivery_skipped: bool = c2.paid_duplicates == 2 and probe_runs[0] == 1
	c2.free()
	c.power_up_effects._entries.erase(PROBE)

	# Gap 3: waiting scares are on disk while they wait, gone once played.
	c.jumpscare_seconds_override = 0.2
	var js := {"power_up_id": "smoke", "power_up_title": "jumpscare", "bits": 1,
		"user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	for i in 3:
		_relay_frame("power_up", js, "", "smoke-ledger-js-%d" % i)
	var while_waiting: Dictionary = ledger_now.call()
	var listed: Array = []
	for item: Dictionary in while_waiting["pending"]:
		listed.append("%s/%s/%s" % [item["table"], item["key"], item["event"].get("relay_event_id", "")])
	var waiting_saved: bool = listed == ["power_up/jumpscare/smoke-ledger-js-1", "power_up/jumpscare/smoke-ledger-js-2"]
	var drained: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 5.0)
	var cleared: bool = drained and (ledger_now.call()["pending"] as Array).is_empty()
	c.jumpscare_seconds_override = 0.0
	c.paid_ledger_path = saved_paths[0]
	c.paid_ledger_tmp_path = saved_paths[1]

	# Restart with the list saved while they waited: both come back, in order.
	RSPaidLedger.write_file(main_p, tmp_p, while_waiting)
	var c3 := RSCustom.new()
	c3.paid_ledger_path = main_p
	c3.paid_ledger_tmp_path = tmp_p
	c3._build_effects()
	var order: Array = []
	var replay_flags: Array = []
	var probe_scare := func(_u, d: RSTwitchEventData) -> void:
		order.append(d.relay_event_id)
		replay_flags.append(d.relay_replay)
		await _wait(0.05)
	c3.power_up_effects.find("jumpscare").run = probe_scare
	c3.extension_effects.find("jumpscare_woman").run = probe_scare
	c3._load_paid_ledger()
	var after_load: Array = []
	for item: Dictionary in ledger_now.call()["pending"]:
		after_load.append(item["event"].get("relay_event_id", ""))
	var restored_drained: bool = await _until(func(): return not c3.jumpscare_queue.is_busy(), 3.0)
	var restored: bool = c3.paid_restored == 2 and c3.paid_restore_skipped == 0 and restored_drained \
		and order == ["smoke-ledger-js-1", "smoke-ledger-js-2"] and replay_flags == [true, true] \
		and after_load == ["smoke-ledger-js-2"] and (ledger_now.call()["pending"] as Array).is_empty()
	var dup_again := RSTwitchEventData.create_from_event_body("channel.custom_power_up_redemption.add", js)
	dup_again.relay_event_id = "smoke-ledger-js-1"
	c3.on_power_up(dup_again)
	var restored_dup: bool = c3.paid_duplicates == 1 and order.size() == 2
	c3.free()

	# A corrupt ledger: loads empty, no error, rewritten as a valid file.
	_write_test_file(main_p, "{\"seen\": {\"paid\": [\"power_up:x\"")
	var c4 := RSCustom.new()
	c4.paid_ledger_path = main_p
	c4.paid_ledger_tmp_path = tmp_p
	c4._build_effects()
	c4._load_paid_ledger()
	var corrupt_ok: bool = c4.paid_seen.size() == 0 and c4.paid_restored == 0 \
		and JSON.parse_string(_read_test_file(main_p)) is Dictionary
	c4.free()
	_remove_test_file(main_p)
	_remove_test_file(tmp_p)
	_remove_paid_bad_files(main_p)

	_report("paid_ledger_restart", idle and saved_first and redelivery_skipped and waiting_saved and cleared \
		and restored and restored_dup and corrupt_ok,
		"id_saved_before_run=%s cheer_saved=%s redelivery_after_restart_skipped=%s waiting_saved=%s (%s) cleared_after_play=%s restored_in_order=%s (order %s, file after load %s) restored_id_dup=%s corrupt_loads_empty=%s" % [
		saved_first, cheer_saved, redelivery_skipped, waiting_saved, ",".join(listed), cleared, restored,
		order, after_load, restored_dup, corrupt_ok])


## RSSummaryMng._on_cheered counts a relay cheer's bits once per envelope id
## (RSSummary.counted_cheers, cheer_duplicates + 1 for the repeat); cheers
## without an id always count. The counted ids are saved with the summary
## (to_dict "counted_cheer_ids") and come back from from_json, so a cheer
## re-delivered after a restart isn't counted twice; an older summary file
## without the key loads with none.
func _test_summary_cheer_dedupe() -> void:
	_begin()
	var mng: RSSummaryMng = RS.summary_mng
	var has_summary: bool = mng.summary != null
	if not has_summary:
		_report("summary_cheer_dedupe", false, "no summary loaded")
		return
	var dup0: int = mng.cheer_duplicates
	# Put the smoke user's summary entry back afterwards (later checks sort users).
	var had_entry: bool = mng.summary.user_interactions.has(SMOKE_USER_ID)
	var bits_before: int = mng.summary.user_interactions[SMOKE_USER_ID].bits_count if had_entry else 0
	var make := func(id: String) -> RSTwitchEventData:
		var d := RSTwitchEventData.create_from_event_body("channel.cheer",
			{"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser",
			"is_anonymous": false, "bits": 50, "message": "smoke"})
		d.relay_event_id = id
		return d
	mng._on_cheered(make.call("smoke-summary-cheer-1"))
	var bits0: int = mng.summary.user_interactions[SMOKE_USER_ID].bits_count
	mng._on_cheered(make.call("smoke-summary-cheer-1"))
	var once: bool = mng.summary.user_interactions[SMOKE_USER_ID].bits_count == bits0 \
		and mng.cheer_duplicates - dup0 == 1
	mng._on_cheered(make.call(""))
	mng._on_cheered(make.call(""))
	var no_id_counts: bool = mng.summary.user_interactions[SMOKE_USER_ID].bits_count == bits0 + 100 \
		and mng.cheer_duplicates - dup0 == 1

	var dict: Dictionary = JSON.parse_string(JSON.stringify(mng.summary.to_dict()))
	var loaded := RSSummaryMng.RSSummary.from_json(dict)
	var saved_ok: bool = loaded.counted_cheers.has("smoke-summary-cheer-1")
	dict.erase("counted_cheer_ids")
	var old_ok: bool = RSSummaryMng.RSSummary.from_json(dict).counted_cheers.size() == 0
	if had_entry:
		mng.summary.user_interactions[SMOKE_USER_ID].bits_count = bits_before
	else:
		mng.summary.user_interactions.erase(SMOKE_USER_ID)

	_report("summary_cheer_dedupe", once and no_id_counts and saved_ok and old_ok,
		"same_id_counted_once=%s no_id_counts_each=%s ids_saved_with_summary=%s old_file_loads=%s (duplicates +%d)" % [
		once, no_id_counts, saved_ok, old_ok, mng.cheer_duplicates - dup0])


## RSEffects.Queue.watchdog_s on a probe queue (not wired to any handler,
## watchdog 0.5 s, gap 0.1 s). An effect that never returns (it awaits
## smoke_watchdog_release) is abandoned after ~watchdog_s: the next entry runs,
## timeouts == 1, one "did not return" error (consumed here). The abandoned
## effect then finishes late, while a newer run is playing: that run is not
## released early and the waiting entry still waits. Afterwards normal entries
## run one at a time in order (their watchdog timers fire after they finished
## and are ignored) and the queue ends idle.
func _test_effect_queue_watchdog() -> void:
	_begin()
	var order: Array = []
	var ended: Array = []
	var late: Array = []
	var start_ms := {}
	var hang := func(_u, d: RSTwitchEventData) -> void:
		order.append(d.bits)
		start_ms[d.bits] = Time.get_ticks_msec()
		await smoke_watchdog_release
		late.append(d.bits)
	var fx := func(_u, d: RSTwitchEventData) -> void:
		order.append(d.bits)
		start_ms[d.bits] = Time.get_ticks_msec()
		await _wait(0.3)
		ended.append(d.bits)

	var tbl := RSEffects.new()
	tbl.add("smoke_wd_hang", hang)
	tbl.add("smoke_wd_fx", fx)
	var q := RSEffects.Queue.new("smoke_watchdog", 4, 0.1)
	q.watchdog_s = 0.5
	tbl.use_queue("smoke_wd_hang", q)
	tbl.use_queue("smoke_wd_fx", q)
	var he: RSEffects.Entry = tbl.find("smoke_wd_hang")
	var fe: RSEffects.Entry = tbl.find("smoke_wd_fx")
	var default_ok: bool = RSEffects.Queue.new("x", 1).watchdog_s == RSEffects.QUEUE_WATCHDOG_S

	var errs_before: PackedStringArray = _logger.take()
	RSEffects.run(he, null, _probe_data(1)) # hangs
	RSEffects.run(fe, null, _probe_data(2))
	RSEffects.run(fe, null, _probe_data(3))
	var second: bool = await _until(func(): return order.size() >= 2, 3.0)
	var delay_s: float = (start_ms.get(2, 0) - start_ms.get(1, 0)) / 1000.0
	var moved_on: bool = second and order == [1, 2] and q.timeouts == 1 \
		and delay_s >= q.watchdog_s - 0.05 and delay_s < q.watchdog_s + 1.0

	# The abandoned effect returns now, while 2 plays and 3 waits.
	smoke_watchdog_release.emit()
	var late_ignored: bool = late == [1] and q.is_busy() and q.waiting_count() == 1 \
		and order == [1, 2] and ended.is_empty() and q.timeouts == 1
	var drained: bool = await _until(func(): return not q.is_busy(), 3.0)
	var after_ok: bool = drained and order == [1, 2, 3] and ended == [2, 3] and q.timeouts == 1

	# Normal path: in order, one at a time, no timeouts (each run 0.3 s < 0.5 s).
	RSEffects.run(fe, null, _probe_data(4))
	RSEffects.run(fe, null, _probe_data(5))
	var drained2: bool = await _until(func(): return not q.is_busy(), 3.0)
	# Let the last runs' watchdog timers fire: they must be ignored.
	await _wait(q.watchdog_s + 0.1)
	var normal_ok: bool = drained2 and order == [1, 2, 3, 4, 5] and ended == [2, 3, 4, 5] \
		and start_ms[5] >= start_ms[4] + 300 and q.timeouts == 1 and q.runs == 5 and not q.is_busy()

	var timeout_errs: int = 0
	var unexpected: PackedStringArray = errs_before
	for m in _logger.take():
		if m.contains("did not return"):
			timeout_errs += 1
		else:
			unexpected.append(m)
	var ok: bool = default_ok and moved_on and late_ignored and after_ok and normal_ok \
		and timeout_errs == 1 and unexpected.is_empty()
	var detail := "default_%.0fs=%s abandoned_after=%.2fs (watchdog %.1f) moved_on=%s late_return_ignored=%s drained=%s normal_in_order=%s timeouts=%d errors=%d order=%s" % [
		RSEffects.QUEUE_WATCHDOG_S, default_ok, delay_s, q.watchdog_s, moved_on, late_ignored, after_ok, normal_ok,
		q.timeouts, timeout_errs, order]
	if not unexpected.is_empty():
		detail += " | unexpected error: %s" % unexpected[0]
	_report("effect_queue_watchdog", ok, detail)


## The queue watchdog's abort hook on the real jumpscare_queue (both paid entries
## have Entry.abort = RSCustom.abort_jumpscare). watchdog_s shortened to 1.5 s. A
## power-up scare shown for 2.3 s (jumpscare_seconds_override) hangs past the
## watchdog while visible; a SKU scare (different id) waits behind it. At ~1.5 s
## the watchdog abandons it (timeouts + 1, one "did not return" error consumed
## here) and the abort hides the face and stops the scream (aborts + 1). The
## waiting scare then shows (1.0 s) at least JUMPSCARE_GAP_S later. The abandoned
## scare's own timer fires at ~2.35 s, while the newer one shows (~1.85-2.85 s):
## the face must stay up (generation check). The newer scare then hides normally
## and is not aborted. Overrides are restored.
func _test_watchdog_abort_jumpscare() -> void:
	_begin()
	const WATCHDOG_S := 1.5
	const HANG_S := 2.3
	const NEXT_S := 1.0
	var c: RSCustom = RS.custom
	var q: RSEffects.Queue = c.jumpscare_queue
	var idle: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 3.0)
	var pu_e: RSEffects.Entry = c.power_up_effects.find("jumpscare")
	var sku_e: RSEffects.Entry = c.extension_effects.find("jumpscare_woman")
	var hooks: bool = pu_e.abort.is_valid() and sku_e.abort.is_valid()
	var pu := {"power_up_id": "smoke", "power_up_title": "jumpscare", "bits": 1, "user_login": SMOKE_USER}
	var sku := {"product_sku": "jumpscare_woman", "bits": 1, "user_login": SMOKE_USER}
	var saved_wd: float = q.watchdog_s
	q.watchdog_s = WATCHDOG_S
	var timeouts0: int = q.timeouts
	var aborts0: int = q.aborts
	var c_aborts0: int = c.jumpscare_aborts
	var runs0: int = q.runs
	var errs_before: PackedStringArray = _logger.take()

	# The first scare reads its show time right after the audio lead, so the
	# override can be shortened for the second one once the first is visible.
	c.jumpscare_seconds_override = HANG_S
	_relay_frame("power_up", pu, "", "smoke-abort-1")
	var shown_a: bool = await _until(_jumpscare_visible, 1.0)
	var a_ms: int = Time.get_ticks_msec()
	c.jumpscare_seconds_override = NEXT_S
	_relay_frame("extension", sku, "", "smoke-abort-2")
	var b_waits: bool = q.is_busy() and q.waiting_count() == 1

	var aborted: bool = await _until(func(): return q.timeouts > timeouts0, WATCHDOG_S + 1.0)
	var abort_ms: int = Time.get_ticks_msec()
	var cleared: bool = aborted and not _jumpscare_visible() and not c.jumpscare_sfx.playing \
		and q.timeouts - timeouts0 == 1 and q.aborts - aborts0 == 1 and c.jumpscare_aborts - c_aborts0 == 1

	var shown_b: bool = await _until(_jumpscare_visible, 1.5)
	var b_ms: int = Time.get_ticks_msec()
	var gap_s: float = (b_ms - abort_ms) / 1000.0
	var next_shows: bool = shown_b and gap_s >= RSCustom.JUMPSCARE_GAP_S and q.runs - runs0 == 2

	# The abandoned scare's timer fires at ~a_ms + HANG_S, inside the newer
	# scare's show; poll every frame until just after it.
	var stale_fire_ms: int = a_ms + int(HANG_S * 1000.0) + 200
	var timing_ok: bool = stale_fire_ms < b_ms + int(NEXT_S * 1000.0) - 50
	var stayed: bool = _jumpscare_visible()
	while Time.get_ticks_msec() < stale_fire_ms:
		await get_tree().process_frame
		stayed = stayed and _jumpscare_visible()
	var not_hidden_by_stale: bool = shown_b and timing_ok and stayed

	var done: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), NEXT_S + 1.5)
	var after_ok: bool = done and not c.jumpscare_sfx.playing and q.timeouts - timeouts0 == 1 \
		and q.aborts - aborts0 == 1 and c.jumpscare_aborts - c_aborts0 == 1 and q.runs - runs0 == 2
	c.jumpscare_seconds_override = 0.0
	q.watchdog_s = saved_wd

	var timeout_errs: int = 0
	var unexpected: PackedStringArray = errs_before
	for m in _logger.take():
		if m.contains("did not return"):
			timeout_errs += 1
		else:
			unexpected.append(m)
	var ok: bool = idle and hooks and shown_a and b_waits and cleared and next_shows and not_hidden_by_stale \
		and after_ok and timeout_errs == 1 and unexpected.is_empty()
	var detail := "hooks=%s shown=%s second_waited=%s abort_cleared=%s next_shows=%s (gap %.2fs, min %.2f) stale_timer_kept_newer=%s (timing_ok %s) drained=%s timeouts=%d aborts=%d errors=%d runs=%d" % [
		hooks, shown_a, b_waits, cleared, next_shows, gap_s, RSCustom.JUMPSCARE_GAP_S, stayed, timing_ok,
		after_ok, q.timeouts - timeouts0, q.aborts - aborts0, timeout_errs, q.runs - runs0]
	if not unexpected.is_empty():
		detail += " | unexpected error: %s" % unexpected[0]
	_report("watchdog_abort_jumpscare", ok, detail)


## Entry.cooldown_s is refused on paid entries like max_age_s (stays 0, one
## "cooldown_s refused" error per attempt, consumed here), so back-to-back paid
## triggers both run; a non-paid entry accepts a cooldown; 0 is accepted on a
## paid entry without an error; every shipped paid entry has cooldown 0.
func _test_paid_cooldown_refused() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var shipped_zero := true
	for t: RSEffects in [c.power_up_effects, c.extension_effects]:
		for k in t.keys():
			var se: RSEffects.Entry = t.find(k)
			shipped_zero = shipped_zero and se.paid and se.cooldown_s == 0.0
	var runs := [0]
	var paid_tbl := RSEffects.new(RSEffects.GATE_NONE, true)
	paid_tbl.add("smoke_paid_cooldown", func(_u, _d): runs[0] += 1)
	var pe: RSEffects.Entry = paid_tbl.find("smoke_paid_cooldown")
	var free_tbl := RSEffects.new(RSEffects.GATE_NONE, false)
	free_tbl.add("smoke_free_cooldown", func(_u, _d): pass)
	var fe: RSEffects.Entry = free_tbl.find("smoke_free_cooldown")

	var errs_before: PackedStringArray = _logger.take()
	pe.cooldown_s = 1.0
	var refusals: int = 0
	var unexpected: PackedStringArray = errs_before
	for m in _logger.take():
		if m.contains("cooldown_s refused"):
			refusals += 1
		else:
			unexpected.append(m)
	pe.cooldown_s = 0.0 # allowed, no error
	fe.cooldown_s = 1.0
	for m in _logger.take():
		unexpected.append(m)
	var refused: bool = pe.paid and pe.cooldown_s == 0.0 and refusals == 1
	var free_ok: bool = not fe.paid and fe.cooldown_s == 1.0
	var r1: RSEffects.RunResult = RSEffects.run(pe, null, _probe_data(1))
	var r2: RSEffects.RunResult = RSEffects.run(pe, null, _probe_data(2))
	var both_ran: bool = runs[0] == 2 and pe.cooldown_skips == 0 \
		and r1 == RSEffects.RunResult.STARTED and r2 == RSEffects.RunResult.STARTED

	var ok: bool = shipped_zero and refused and free_ok and both_ran and unexpected.is_empty()
	var detail := "shipped_paid_zero=%s paid_refused=%s (errors %d) non_paid_accepts=%s paid_back_to_back_ran=%s" % [
		shipped_zero, refused, refusals, free_ok, both_ran]
	if not unexpected.is_empty():
		detail += " | unexpected error: %s" % unexpected[0]
	_report("paid_cooldown_refused", ok, detail)


func _test_sfx_commands() -> void:
	# Only commands whose sound ships in res://local_res. !yippee, !beginning,
	# !twist_it and !c_source load from the user's data-dir sfx folder and would
	# fail on a clean data dir; !discord/!mika/!scawy/!irad also send chat.
	_begin()
	var custom_sfx: AudioStreamPlayer = RS.custom.get_node("sfx_custom")
	var results: PackedStringArray = []
	var ok := true
	var cases := [
		["knock", func(): RS.custom.knock(), custom_sfx],
		["fart", func(): RS.custom.play_fart(), custom_sfx],
		["reward_fart", func(): _eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("fart")), custom_sfx],
		["reward_smoke_chirp", func(): _eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("smoke chirp")), custom_sfx],
		["d", func(): RS.custom.play_discord_notification(), RS.get_node("sfx/discord")],
		["quack", func(): RS.play_sfx("", null, PackedStringArray(), "quack"), RS.get_node("sfx/quack")],
	]
	for c in cases:
		var player: AudioStreamPlayer = c[2]
		player.stop()
		c[1].call()
		var playing: bool = await _until(func(): return player.playing and player.stream != null, 1.0)
		ok = ok and playing
		results.append("%s=%s" % [c[0], playing])
		player.stop()
	if not RS.get_node("sfx/discord").stream:
		results.append("(sfx/discord has no stream)")
	elif results.has("d=false"):
		results.append("(!d calls RS.play_sfx(\"discord\"), which lands in _from_username, so `which` is empty)")
	_report("sfx_commands", ok, " ".join(results))


## !discord (RSCustom.discord) posts "Join Discord: <RS.settings.discord_url>"
## and plays sfx/discord: the default link, a configured one, a padded one
## (trimmed); a blank or whitespace URL posts nothing and plays nothing. The
## reply goes to RSCustom.chat_hook instead of Twitch chat.
func _test_discord_command() -> void:
	_begin()
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var saved_url: String = s.discord_url
	var start_default: bool = saved_url == RSSettings.DISCORD_URL_DEFAULT
	var player: AudioStreamPlayer = RS.get_node("sfx/discord")
	var sent: Array[String] = []
	c.chat_hook = func(m: String) -> void: sent.append(m)
	var cases := [
		[RSSettings.DISCORD_URL_DEFAULT, "Join Discord: https://discord.gg/4YhKaHkcMb"],
		["https://discord.gg/smokeConfigured", "Join Discord: https://discord.gg/smokeConfigured"],
		["  https://discord.gg/smokePadded \t", "Join Discord: https://discord.gg/smokePadded"],
		["", ""],
		["   ", ""],
	]
	var ok: bool = start_default
	var results: PackedStringArray = []
	for cs in cases:
		s.discord_url = cs[0]
		sent.clear()
		player.stop()
		c.discord()
		var want: String = cs[1]
		var played: bool
		if want.is_empty():
			await _physics_frames(3)
			played = player.playing
		else:
			played = await _until(func(): return player.playing, 1.0)
		var got: String = sent[0] if sent.size() == 1 else ("<none>" if sent.is_empty() else "<%d messages>" % sent.size())
		var case_ok: bool = (sent.is_empty() and not played) if want.is_empty() \
			else (sent.size() == 1 and sent[0] == want and played)
		case_ok = case_ok and c.discord_reply() == want
		ok = ok and case_ok
		results.append("'%s'->'%s' sfx=%s %s" % [cs[0].strip_edges(), got, played, "ok" if case_ok else "BAD"])
		player.stop()
	c.chat_hook = Callable()
	s.discord_url = saved_url
	_report("discord_command", ok, "start_default=%s %s" % [start_default, " | ".join(results)])


func _test_beer_nye() -> void:
	_begin()
	var vp: VideoStreamPlayer = RS.custom.video_player
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Beer Nye!"))
	var ok: bool = await _until(func(): return is_instance_valid(vp) and vp.visible and vp.is_playing(), 2.0)
	var detail := "video visible+playing=%s stream=%s" % [ok, vp.stream.resource_path if is_instance_valid(vp) and vp.stream else "<none>"]
	if is_instance_valid(vp):
		vp.stop()
		RS.custom._on_beer_nye_finished()
	_report("reward_beer_nye", ok, detail)


func _test_chat_notification(user: RSUser) -> void:
	_begin()
	var before := RS.get_child_count()
	RS.settings.chat_notifications_enabled = false
	RS.custom.add_notification_scene(user)
	var suppressed: bool = RS.get_child_count() == before
	RS.settings.chat_notifications_enabled = true
	RS.custom.add_notification_scene(user)
	var added: bool = RS.get_child_count() == before + 1
	var freed: bool = await _until(func(): return RS.get_child_count() == before, 3.0)
	_report("chat_notification", suppressed and added and freed, "disabled_suppresses=%s spawned=%s freed_after_1.5s=%s" % [suppressed, added, freed])


func _test_names_toggle_off() -> void:
	# The names effect itself renders text through a SubViewport, which the
	# headless dummy renderer cannot read back, so only the toggle is checked.
	await _settle()
	_begin()
	# Counts name bodies only: earlier effects (e.g. the 20 s menu_laser sweep)
	# can still destroy or spawn other bodies during the wait.
	RS.settings.names_on_screen_enabled = false
	var before := _name_bodies()
	RS.btn_floating_menu._on_btn_names_pressed()
	await _physics_frames(10)
	var ok: bool = _name_bodies() == before
	_report("names_disabled_by_config", ok, "name bodies %d -> %d with names_on_screen_enabled=false" % [before, _name_bodies()])


## Live name bodies (RSPhysicsScene.generate_text_rigidbody) in the physics scene.
func _name_bodies() -> int:
	var n := 0
	for b in RS.physic_scene.bodies.get_children():
		if b.get_script() == LB_RIGIDBODY_SCRIPT and not b.is_queued_for_deletion():
			n += 1
	return n


func _test_eventsub_events_dispatch() -> void:
	# follow/raid/cheer end in the names effect (not renderable headless), so they
	# run with names disabled: this checks parsing + dispatch + summary bookkeeping.
	_begin()
	RS.settings.names_on_screen_enabled = false
	var base := {"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	_eventsub("channel.follow", base.merged({"followed_at": "2026-01-01T00:00:00Z"}))
	_eventsub("channel.raid", {"from_broadcaster_user_id": str(SMOKE_USER_ID), "from_broadcaster_user_login": SMOKE_USER, "from_broadcaster_user_name": "RsoSmokeUser", "viewers": 3})
	_eventsub("channel.cheer", base.merged({"is_anonymous": false, "message": "smoke", "bits": 300}))
	_eventsub("channel.subscribe", base.merged({"tier": "1000", "is_gift": false}))
	await _physics_frames(10)
	RS.settings.names_on_screen_enabled = true
	var tracked: bool = RS.summary_mng.has_current_user(SMOKE_USER_ID)
	_report("eventsub_follow_raid_cheer_sub", tracked, "dispatched without errors; summary tracks user=%s" % tracked)


## Live follow/raid/sub alerts (RSCustom.show_event_alert), i.e. CanvasLayers in
## group RSCustom.EVENT_ALERT_GROUP that are not already queued for deletion.
func _event_alerts() -> Array[Node]:
	var out: Array[Node] = []
	for n in get_tree().get_nodes_in_group(RSCustom.EVENT_ALERT_GROUP):
		if not n.is_queued_for_deletion():
			out.append(n)
	return out


func _test_event_alerts() -> void:
	# Each EventSub event must spawn one alert layer (meta event_kind, Label
	# lb_event_alert naming the user) even with "Names on screen" off; with
	# event_alerts_enabled=false none may spawn. No pixel checks.
	_begin()
	for n in _event_alerts(): # leftovers from eventsub_follow_raid_cheer_sub
		n.queue_free()
	await get_tree().process_frame
	RS.settings.names_on_screen_enabled = false
	RS.settings.event_alerts_enabled = true
	var base := {"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	var cases := [
		["follow", "channel.follow", base.merged({"followed_at": "2026-01-01T00:00:00Z"})],
		["raid", "channel.raid", {"from_broadcaster_user_id": str(SMOKE_USER_ID), "from_broadcaster_user_login": SMOKE_USER, "from_broadcaster_user_name": "RsoSmokeUser", "viewers": 3}],
		["sub", "channel.subscribe", base.merged({"tier": "1000", "is_gift": false})],
	]
	var results: PackedStringArray = []
	var ok := true
	for c in cases:
		var prev := _event_alerts()
		_eventsub(c[1], c[2])
		var spawned: bool = await _until(func(): return _event_alerts().size() == prev.size() + 1, 1.0)
		var kind_ok := false
		var text_ok := false
		if spawned:
			var layer: Node = null
			for n in _event_alerts():
				if not prev.has(n):
					layer = n
			kind_ok = layer is CanvasLayer and String(layer.get_meta("event_kind", "")) == c[0]
			var lb: Label = layer.get_node_or_null("lb_event_alert") as Label if layer else null
			text_ok = lb != null and lb.text.contains("RsoSmokeUser")
		var case_ok: bool = spawned and kind_ok and text_ok
		ok = ok and case_ok
		results.append("%s=%s" % [c[0], case_ok])
	var freed: bool = await _until(func(): return _event_alerts().is_empty(),
		RSCustom.EVENT_ALERT_HOLD + 2.0 * RSCustom.EVENT_ALERT_FADE + 2.0)
	RS.settings.event_alerts_enabled = false
	for c in cases:
		_eventsub(c[1], c[2])
	await _physics_frames(10)
	var suppressed: bool = _event_alerts().is_empty()
	RS.settings.event_alerts_enabled = true
	RS.settings.names_on_screen_enabled = true
	_report("event_alerts", ok and freed and suppressed, "%s (names off) freed_after_hold=%s disabled_suppresses=%s" % [
		" ".join(results), freed, suppressed])


## Prints logged while `fire` runs (synchronously), via SmokeLogger.capture_prints.
func _capture_prints(fire: Callable) -> PackedStringArray:
	_logger.take_prints()
	_logger.capture_prints = true
	fire.call()
	_logger.capture_prints = false
	return _logger.take_prints()


## Index of the first line at or after `from` containing `needle`, or -1.
func _line_index(lines: PackedStringArray, needle: String, from: int) -> int:
	for i in range(maxi(from, 0), lines.size()):
		if lines[i].contains(needle):
			return i
	return -1


func _test_follow_alert_logging() -> void:
	# One channel.follow must log every step of the follow-to-alert chain at info,
	# in order (RSTwitcher, RSCustom, RSEventAlerts loggers on in project.godot),
	# and with event_alerts_enabled=false the skip must be logged. The whole chain
	# runs synchronously inside on_event (names off), so no waiting is needed.
	_begin()
	for n in _event_alerts():
		n.queue_free()
	await get_tree().process_frame
	var names_was: bool = RS.settings.names_on_screen_enabled
	var alerts_was: bool = RS.settings.event_alerts_enabled
	RS.settings.names_on_screen_enabled = false
	RS.settings.event_alerts_enabled = true
	var follow := {"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER, "user_name": "RsoSmokeUser",
		"followed_at": "2026-01-01T00:00:00Z"}
	var lines := _capture_prints(func(): _eventsub("channel.follow", follow))
	var steps := [
		"Follow received: channel.follow user=%s" % SMOKE_USER,
		"on_followed: user=%s" % SMOKE_USER,
		"show_event_alert(follow) called: RsoSmokeUser just followed!",
		"Event alert (follow) banner added in slot 0 (0 other live)",
		"Event alert (follow) sfx 'event_alert' play called: playing=",
		"on_followed: destructibles_names(%s) called" % SMOKE_USER,
	]
	var at := -1
	var missing := ""
	for step: String in steps:
		var i := _line_index(lines, step, at + 1)
		if i < 0:
			missing = step
			break
		at = i
	var in_order: bool = missing.is_empty()
	for n in _event_alerts():
		n.queue_free()
	await get_tree().process_frame
	RS.settings.event_alerts_enabled = false
	var off_lines := _capture_prints(func(): _eventsub("channel.follow", follow))
	var skip_i := _line_index(off_lines, "Event alert (follow) skipped: event_alerts_enabled is off", 0)
	var skip_logged: bool = skip_i >= 0 and _line_index(off_lines, "Event alert (follow) banner added", 0) < 0 \
		and _line_index(off_lines, "on_followed: destructibles_names(", skip_i + 1) > skip_i
	RS.settings.event_alerts_enabled = alerts_was
	RS.settings.names_on_screen_enabled = names_was
	var leak := false
	# The chain's own lines must name the user only, never the user id.
	for line: String in lines + off_lines:
		var chain_line: bool = line.contains("Follow received:") or line.contains("on_followed:") \
			or line.contains("show_event_alert(follow)") or line.contains("Event alert (follow)")
		if chain_line and line.contains(str(SMOKE_USER_ID)):
			leak = true
	_report("follow_alert_logging", in_order and skip_logged and not leak,
		"chain_logged_in_order=%s%s disabled_skip_logged=%s user_id_in_log=%s (%d+%d lines)" % [
		in_order, "" if in_order else " (missing: '%s')" % missing, skip_logged, leak, lines.size(), off_lines.size()])


func _test_event_alerts_gift_bomb() -> void:
	# A gift-sub bomb: 15 channel.subscribe events in one frame. At most
	# EVENT_ALERT_MAX_SLOTS alerts may be live, every label must sit in a valid
	# slot that fits the configured window height, and the sfx must be requested
	# exactly once for the whole burst.
	_begin()
	for n in _event_alerts():
		n.queue_free()
	await get_tree().process_frame
	RS.settings.names_on_screen_enabled = false
	RS.settings.event_alerts_enabled = true
	var sfx_before: int = RS.custom.event_alert_sfx_plays
	for i in 15:
		_eventsub("channel.subscribe", {"user_id": str(SMOKE_USER_ID), "user_login": SMOKE_USER,
			"user_name": "RsoSmokeUser", "tier": "1000", "is_gift": true})
	await _physics_frames(3) # let the labels lay out
	var live := _event_alerts()
	var count_ok: bool = live.size() >= 1 and live.size() <= RSCustom.EVENT_ALERT_MAX_SLOTS
	# Headless runs use a tiny (64x64) viewport, so check against the project's
	# configured window height instead of the live viewport. Labels are anchored
	# top-wide with fixed pixel offsets, so their y does not depend on viewport size.
	var win_h := float(ProjectSettings.get_setting("display/window/size/viewport_height", 1080))
	var max_bottom := RSCustom.EVENT_ALERT_TOP + RSCustom.EVENT_ALERT_MAX_SLOTS * RSCustom.EVENT_ALERT_SPACING
	var slots_fit := max_bottom <= win_h
	var offscreen := 0
	for n in live:
		var lb: Label = n.get_node_or_null("lb_event_alert") as Label
		var slot := int(n.get_meta("slot", -1))
		var in_bounds := lb != null and slot >= 0 and slot < RSCustom.EVENT_ALERT_MAX_SLOTS \
			and is_equal_approx(lb.offset_top, RSCustom.EVENT_ALERT_TOP + slot * RSCustom.EVENT_ALERT_SPACING) \
			and lb.offset_bottom <= max_bottom
		if not in_bounds:
			offscreen += 1
	var sfx_plays: int = RS.custom.event_alert_sfx_plays - sfx_before
	var freed: bool = await _until(func(): return _event_alerts().is_empty(),
		RSCustom.EVENT_ALERT_HOLD + 2.0 * RSCustom.EVENT_ALERT_FADE + 2.0)
	RS.settings.names_on_screen_enabled = true
	_report("event_alerts_gift_bomb", count_ok and slots_fit and offscreen == 0 and sfx_plays == 1 and freed,
		"15 subs -> live=%d (max %d) offscreen=%d slots_bottom=%.0f window_h=%.0f sfx_plays=%d freed=%s" % [
		live.size(), RSCustom.EVENT_ALERT_MAX_SLOTS, offscreen, max_bottom, win_h, sfx_plays, freed])


## A fresh live "Turn Stream Off" Power-up with its toggle on
## (turn_stream_off_power_up_enabled; no OBS host is set here, so nothing
## connects): the alert bar shows the 10 s countdown with NO visible cancel
## button. The test cancels it in code before the countdown would call OBS
## stop_stream (the full path, StopStream to a fake OBS, is
## turn_stream_off_power_up_stop_stream).
func _test_alert_stop_streaming() -> void:
	_begin()
	var vb: VBoxContainer = RS.alert_scene.vb_cnt
	var before := vb.get_child_count()
	var saved_toggle: bool = RS.settings.turn_stream_off_power_up_enabled
	RS.settings.turn_stream_off_power_up_enabled = true
	# Live (after "ready", relay_cursor), and not older than the newest relay event.
	RS.nivek_relay._newest_ts = -1.0
	_relay_frame("power_up", _turn_off_body(), _slots_time(0), "smoke-turnoff-alert-%d" % randi())
	var shown: bool = await _until(func(): return vb.get_child_count() > before and RS.alert_scene.visible, 2.0)
	var no_cancel := true
	var bars := 0
	var duration := -1.0
	# Cancel before the 10 s countdown would call OBS stop_stream.
	for child in vb.get_children():
		if child is RSAlertBar:
			bars += 1
			no_cancel = no_cancel and not child.btn_close.visible
			duration = child.progress_time_left.max_value
			child.cancel()
	await _physics_frames(3)
	RS.settings.turn_stream_off_power_up_enabled = saved_toggle
	var ten_s: bool = is_equal_approx(duration, RSAlertOverlay.DURATION) and RSAlertOverlay.DURATION == 10.0
	_report("turn_stream_off_alert", shown and bars == 1 and no_cancel and ten_s,
		"alert bar shown=%s bars=%d cancel_button_hidden=%s countdown=%.1f s (cancelled in code before OBS call)" % [shown, bars, no_cancel, duration])


## NoOBSWS against the fake OBS v5 server (FakeObsServer, 127.0.0.1) with
## custom OBS names (RSSettings.OBS_NAME_DEFAULTS), kevin_channel_extras on:
## - start_reads: start_connection() connects, authenticates and reads the
##   mute state of the custom mic input (a name with a comma) and browser
##   input, never a default name ("Mic/Aux", "Brave"); the muted mic shows the
##   custom mute icon in the custom overlay scene (GetSceneItemId +
##   SetSceneItemEnabled).
## - events: InputMuteStateChanged for the custom browser input updates
##   is_brave_muted; one for the default mic name changes nothing.
## - toggles: toggle_mic_mute / toggle_brave_mute send SetInputMute to the
##   custom names.
## - rename_refresh (review follow-up of PR #96): renaming the mic and the
##   browser input in the config window's OBS names drawer (Enter) while
##   connected reads the new inputs' mute state (NoOBSWS.refresh_input_mute),
##   so the cached state is the new input's; renaming another name, or with
##   kevin_channel_extras off, reads nothing.
## - do_it_comma: obs_do_it_media "Clip\, One.mp4" (a comma inside the name,
##   written "\,") makes "Do it!" restart the media source "Clip, One.mp4";
##   RSSettings.split_obs_name_list keeps the old comma-separated format
##   (and the default list) as it was and keeps other backslashes.
## The OBS settings and names are put back and saved, the socket closed.
func _test_obs_custom_names_fake_obs() -> void:
	await _settle()
	_begin()
	const NAME := "obs_custom_names_fake_obs"
	var obs: NoOBSWS = RS.no_obs_ws
	var wc: RSWinConfig = RS.win_config
	var c: RSCustom = RS.custom
	var s: RSSettings = RS.settings
	var password := "smoke-obs-names-pw-%d" % randi()
	var fake := FakeObsServer.new(password)
	var saved_tick: float = obs.tick_freq
	var saved := {"extras": s.kevin_channel_extras, "url": s.obs_websocket_url, "port": s.obs_websocket_port,
		"password": s.obs_websocket_password, "toggle": s.turn_stream_off_power_up_enabled}
	var was_names: Dictionary = {}
	for key: StringName in RSSettings.OBS_NAME_DEFAULTS:
		was_names[key] = s.get(key)
	var saved_state := [obs.is_mic_muted, obs.is_brave_muted, obs.is_stream_on, obs.is_pixelate_on]
	var hooked_events: bool = not obs.event_received.is_connected(obs._on_event_received)
	var bad := PackedStringArray()

	var listening: bool = fake.listen()
	obs.tick_freq = 0.0
	s.kevin_channel_extras = true
	s.turn_stream_off_power_up_enabled = false
	s.obs_websocket_url = "127.0.0.1"
	s.obs_websocket_port = fake.port
	s.obs_websocket_password = password
	s.obs_mic_input = "Smoke Mic, Left"
	s.obs_browser_input = "SmokeBrowser"
	s.obs_overlay_scene = "SmokeScene"
	s.obs_mute_icon_source = "SmokeMuteIcon"
	s.obs_do_it_media = "Clip\\, One.mp4"
	wc.load_obs_name_fields()
	fake.input_muted = {"Smoke Mic, Left": true, "SmokeBrowser": false, "Mic/Aux": false, "Brave": true,
		"SmokeMic2": true, "SmokeBrowser2": true}
	# start() is disabled in RSMain; its event hookup is what this check needs.
	if hooked_events:
		obs.event_received.connect(obs._on_event_received)

	# --- start_reads ---
	obs.start_connection() # not awaited: it waits for the fake's answers
	var read: bool = await _obs_until(fake, func(): return fake.count_requests("GetSourceFilter") >= 1 \
		and fake.count_requests("SetSceneItemEnabled") >= 1 and fake.responses_sent >= fake.requests.size(), 4.0)
	var start_ok: bool = listening and read and obs.is_identified and obs.is_mic_muted and not obs.is_brave_muted \
		and fake.count_requests("GetInputMute", {"inputName": "Smoke Mic, Left"}) == 1 \
		and fake.count_requests("GetInputMute", {"inputName": "SmokeBrowser"}) == 1 \
		and fake.count_requests("GetInputMute", {"inputName": "Mic/Aux"}) == 0 \
		and fake.count_requests("GetInputMute", {"inputName": "Brave"}) == 0 \
		and fake.count_requests("GetSceneItemId", {"sceneName": "SmokeScene", "sourceName": "SmokeMuteIcon"}) == 1 \
		and fake.count_requests("SetSceneItemEnabled", {"sceneName": "SmokeScene", "sceneItemId": 7, "sceneItemEnabled": true}) == 1
	if not start_ok:
		bad.append("start_reads(listening=%s read=%s identified=%s mic=%s browser=%s requests=%s)" % [
			listening, read, obs.is_identified, obs.is_mic_muted, obs.is_brave_muted, fake.requests])

	# --- events ---
	fake.send_event("InputMuteStateChanged", {"inputName": "SmokeBrowser", "inputMuted": true})
	fake.send_event("InputMuteStateChanged", {"inputName": "Mic/Aux", "inputMuted": false})
	var ev: bool = await _obs_until(fake, func(): return obs.is_brave_muted, 2.0)
	await _obs_until(fake, func(): return false, 0.2)
	if not (ev and obs.is_brave_muted and obs.is_mic_muted):
		bad.append("events(browser=%s mic=%s)" % [obs.is_brave_muted, obs.is_mic_muted])

	# --- toggles ---
	obs.toggle_mic_mute()
	obs.toggle_brave_mute()
	var tg: bool = await _obs_until(fake, func(): return fake.count_requests("SetInputMute") >= 2, 2.0)
	if not (tg and fake.count_requests("SetInputMute", {"inputName": "Smoke Mic, Left", "inputMuted": false}) == 1 \
			and fake.count_requests("SetInputMute", {"inputName": "SmokeBrowser", "inputMuted": false}) == 1 \
			and fake.count_requests("SetInputMute", {"inputName": "Mic/Aux"}) == 0 \
			and fake.count_requests("SetInputMute", {"inputName": "Brave"}) == 0 \
			and not obs.is_mic_muted and not obs.is_brave_muted):
		bad.append("toggles(sent=%s mic=%s browser=%s)" % [tg, obs.is_mic_muted, obs.is_brave_muted])

	# --- rename_refresh ---
	var ref0: int = obs.input_mute_refreshes
	(wc.obs_name_edits[&"obs_mic_input"] as LineEdit).text = "SmokeMic2"
	(wc.obs_name_edits[&"obs_browser_input"] as LineEdit).text = " SmokeBrowser2 "
	wc.apply_obs_name_fields()
	var rr: bool = await _obs_until(fake, func(): return obs.is_mic_muted and obs.is_brave_muted, 2.0)
	var rename_ok: bool = rr and obs.input_mute_refreshes == ref0 + 2 \
		and fake.count_requests("GetInputMute", {"inputName": "SmokeMic2"}) == 1 \
		and fake.count_requests("GetInputMute", {"inputName": "SmokeBrowser2"}) == 1
	# Another name changed: no read. Extras off: no read.
	var gim0: int = fake.count_requests("GetInputMute")
	(wc.obs_name_edits[&"obs_overlay_scene"] as LineEdit).text = "SmokeScene2"
	wc.apply_obs_name_fields()
	s.kevin_channel_extras = false
	(wc.obs_name_edits[&"obs_mic_input"] as LineEdit).text = "SmokeMic3"
	wc.apply_obs_name_fields()
	s.kevin_channel_extras = true
	await _obs_until(fake, func(): return false, 0.3)
	var quiet: bool = obs.input_mute_refreshes == ref0 + 2 and fake.count_requests("GetInputMute") == gim0
	if not (rename_ok and quiet):
		bad.append("rename_refresh(updated=%s refreshes=%d quiet=%s mic=%s browser=%s)" % [
			rr, obs.input_mute_refreshes - ref0, quiet, obs.is_mic_muted, obs.is_brave_muted])

	# --- do_it_comma ---
	c.play_doit()
	var di: bool = await _obs_until(fake, func(): return fake.count_requests("TriggerMediaInputAction") >= 1, 2.0)
	var split_ok: bool = s.obs_name_list(&"obs_do_it_media") == PackedStringArray(["Clip, One.mp4"]) \
		and RSSettings.split_obs_name_list("a.mp4, b.mp4 ,, c.mp4") == PackedStringArray(["a.mp4", "b.mp4", "c.mp4"]) \
		and RSSettings.split_obs_name_list(RSSettings.OBS_NAME_DEFAULTS[&"obs_do_it_media"]) == PackedStringArray(["do_it_1.mp4", "do_it_2.mp4", "do_it_3.mp4"]) \
		and RSSettings.split_obs_name_list("A\\, B, C\\,, D\\x") == PackedStringArray(["A, B", "C,", "D\\x"]) \
		and RSSettings.split_obs_name_list(" , ").is_empty()
	if not (di and split_ok and fake.count_requests("TriggerMediaInputAction", {"inputName": "Clip, One.mp4"}) == 1):
		bad.append("do_it_comma(sent=%s split=%s requests=%s)" % [di, split_ok, fake.request_data])

	# --- restore ---
	if hooked_events and obs.event_received.is_connected(obs._on_event_received):
		obs.event_received.disconnect(obs._on_event_received)
	obs.disconnect_obs()
	fake.stop()
	obs.tick_freq = saved_tick
	for key: StringName in was_names:
		s.set(key, was_names[key])
	s.kevin_channel_extras = saved["extras"]
	s.obs_websocket_url = saved["url"]
	s.obs_websocket_port = saved["port"]
	s.obs_websocket_password = saved["password"]
	s.turn_stream_off_power_up_enabled = saved["toggle"]
	wc.load_obs_name_fields()
	RS.save_settings()
	await _physics_frames(2)
	obs.is_brave_muted = saved_state[1]
	obs.is_stream_on = saved_state[2]
	obs.is_pixelate_on = saved_state[3]
	var closed: bool = not obs.has_socket() and not obs.is_identified
	_report(NAME, bad.is_empty() and closed,
		"start_reads events toggles rename_refresh do_it_comma bad=[%s] closed=%s" % [", ".join(bad), closed])


# ============================ Turn Stream Off =================================
# _test_turn_stream_off drives every Turn Stream Off check against ONE fake OBS
# WebSocket v5 server on 127.0.0.1 (FakeObsServer, polled by _obs_until), with
# the countdown shortened (RSAlertOverlay.stop_streaming_duration_override; 10 s
# in production) and NoOBSWS polling every frame (tick_freq 0) to keep it fast.
# Relay frames use nivek's real envelope (overlayrelay.Event: seq, id, kind,
# data, ts): the event's time is the envelope "ts" (the stored created_at, the
# same value live and on replay); data has no created_at. The Bits trigger is
# the "Turn Stream Off" Power-up only (relay kind power_up); there is no
# Extension SKU for it. The OBS host/port/password go through the config
# window's drawer fields (apply_obs_fields) and are reset at the end. Checks:
#   turn_stream_off_off_no_obs           the toggle off (the default): nothing
#                                        connected at Start, setting the OBS
#                                        fields connects nothing, and a live
#                                        "Turn Stream Off" Power-up and a
#                                        "Shut down stream" channel-point
#                                        reward (retired, no effect)
#                                        (kevin_channel_extras ON) do nothing.
#   turn_stream_off_replay_stale_skipped Power-up toggle on and OBS connected:
#                                        Power-ups replayed after a reconnect
#                                        (fresh ts, and old ts), flagged
#                                        backfill, an old ts, no ts and an
#                                        unparseable ts never start the
#                                        countdown and never send StopStream.
#   turn_stream_off_no_extension_sku     Power-up toggle on, kevin_channel_extras
#                                        ON: live Extension (Bits product) events
#                                        named like the feature never start the
#                                        countdown (not wired to any SKU), and
#                                        Power-up titles that differ in case or
#                                        whitespace are not matched.
#   turn_stream_off_power_up_stop_stream a fresh live Power-up (envelope ts
#                                        only): countdown bar naming the
#                                        redeemer with the Power-up wording (no
#                                        buy/spend/purchase/donate), alert sfx,
#                                        no visible cancel button, then
#                                        StopStream reaches the fake OBS
#                                        (authenticated). The same message id
#                                        again is a duplicate.
#   turn_stream_off_overlap_one_countdown two more Power-ups (new ids) while
#                                        the countdown bar is up: one bar, one
#                                        StopStream, the others logged and
#                                        counted as overlapping, not started.
#   turn_stream_off_reward_retired       Power-up toggle on, kevin_channel_extras
#                                        OFF: a live "Shut down stream"
#                                        channel-point reward starts no
#                                        countdown and sends no StopStream; no
#                                        reward toggle, setting or effect entry
#                                        exists.
#   turn_stream_off_power_up_extras_off  kevin_channel_extras OFF: a fresh live
#                                        Power-up still counts down and sends
#                                        StopStream (not a Kevin extra).
#   turn_stream_off_obs_disconnect       the toggle off again: the OBS socket
#                                        is closed.
#   turn_stream_off_no_secret_logged     with the NoOBSWS / RSCustom loggers on
#                                        (debug), nothing printed or logged holds
#                                        the password, the base64 secret or the
#                                        Identify authentication string (and the
#                                        capture did see the OBS log lines).
const TURN_STREAM_OFF_TEST_DURATION_S := 0.25
## Countdown for turn_stream_off_overlap_one_countdown: long enough to send
## the overlapping triggers while the bar is up.
const TURN_STREAM_OFF_OVERLAP_DURATION_S := 1.5
## On-stream wording that must never describe Bits on a Turn Stream Off banner.
const TURN_STREAM_OFF_FORBIDDEN_WORDS: Array[String] = ["bought", "buy", "spend", "spent", "purchase", "donate"]


## Polls the fake OBS server every process frame until `cond` is true or
## `timeout_s` passes.
func _obs_until(fake: FakeObsServer, cond: Callable, timeout_s: float) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		fake.poll()
		if cond.call():
			return true
		await get_tree().process_frame
	fake.poll()
	return cond.call()


## A "Turn Stream Off" power_up payload as nivek sends it (PowerUpPayload: no
## created_at; the time is the envelope ts). `extra` is merged in.
func _turn_off_body(extra: Dictionary = {}) -> Dictionary:
	var d := {"power_up_id": "smoke-turn-off", "power_up_title": RSCustom.TURN_STREAM_OFF_POWER_UP, "bits": 500,
		"user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	d.merge(extra, true)
	return d


## An extension (Bits product) payload as nivek sends it (ExtensionPayload).
func _turn_off_sku_body(sku: String) -> Dictionary:
	return {"product_sku": sku, "bits": 1000, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}


## Instance ids of the alert overlay's current children.
func _alert_child_ids() -> Array[int]:
	var out: Array[int] = []
	for c in RS.alert_scene.vb_cnt.get_children():
		out.append(c.get_instance_id())
	return out


## RSAlertBar children of the alert overlay whose id is not in `before_ids`.
func _new_alert_bars(before_ids: Array[int]) -> Array[RSAlertBar]:
	var out: Array[RSAlertBar] = []
	for c in RS.alert_scene.vb_cnt.get_children():
		if c is RSAlertBar and not before_ids.has(c.get_instance_id()) and not c.is_queued_for_deletion():
			out.append(c)
	return out


## True when the bar text names no Bits purchase (TURN_STREAM_OFF_FORBIDDEN_WORDS).
func _turn_stream_off_wording_ok(text: String) -> bool:
	var t := text.to_lower()
	for w: String in TURN_STREAM_OFF_FORBIDDEN_WORDS:
		if t.contains(w):
			return false
	return true


## Fires one live Turn Stream Off trigger (`send`), waits for its bar, then for
## the StopStream it ends in. Returns {bar_up, no_cancel, text, stop} (text =
## the bar's bbcode, "" if no bar).
func _turn_stream_off_fire_and_stop(fake: FakeObsServer, send: Callable) -> Dictionary:
	var obs: NoOBSWS = RS.no_obs_ws
	var bars0: Array[int] = _alert_child_ids()
	var sent0: int = obs.stop_stream_sent
	var req0: int = fake.requests.size()
	send.call()
	var bar_up: bool = await _obs_until(fake, func(): return not _new_alert_bars(bars0).is_empty(), 1.5)
	var bars: Array[RSAlertBar] = _new_alert_bars(bars0)
	var bar: RSAlertBar = bars[0] if not bars.is_empty() else null
	var out := {"bar_up": bar_up, "no_cancel": bar != null and not bar.btn_close.visible and bar.btn_close.disabled,
		"text": bar.text if bar != null else "", "stop": false}
	var got: bool = await _obs_until(fake, func(): return fake.requests.size() > req0 and fake.responses_sent >= fake.requests.size(),
		TURN_STREAM_OFF_TEST_DURATION_S + 2.0)
	out["stop"] = got and fake.requests.size() == req0 + 1 and fake.requests[req0] == "StopStream" \
		and obs.stop_stream_sent == sent0 + 1
	return out


func _test_turn_stream_off() -> void:
	var wc: RSWinConfig = RS.win_config
	var obs: NoOBSWS = RS.no_obs_ws
	var c: RSCustom = RS.custom
	var relay: RSNivekRelay = RS.nivek_relay
	var s: RSSettings = RS.settings
	var saved_relay := _goal_relay_save()
	var saved_extras: bool = s.kevin_channel_extras
	var saved_obs_log := [NoOBSWS._log.enabled, NoOBSWS._log.debug]
	var saved_custom_log := [RSCustom._log.enabled, RSCustom._log.debug]
	var saved_tick: float = obs.tick_freq
	var password := "smoke-obs-pw-%d" % randi()
	var fake := FakeObsServer.new(password)
	var ready_frame := JSON.stringify({"type": "ready"}).to_utf8_buffer()

	# --- off: nothing connects, nothing fires ---
	_begin()
	_logger.take_prints()
	_logger.take_all()
	_logger.capture_prints = true
	_logger.capture_all = true
	NoOBSWS._log.set_enabled(true)
	NoOBSWS._log.debug = true
	RSCustom._log.set_enabled(true)
	RSCustom._log.debug = true
	obs.tick_freq = 0.0
	var listening: bool = fake.listen()
	var defaults_off: bool = not s.turn_stream_off_power_up_enabled
	var started_off: bool = RS.overlay_active and obs.connect_attempts == 0 and not obs.has_socket()
	var attempts0: int = obs.connect_attempts
	# OBS settings through the drawer's fields (Enter): saved, and since the
	# overlay runs this asks for a reconnect, which the toggle being off refuses.
	wc.ln_obs_host.text = " 127.0.0.1 "
	wc.ln_obs_port.text = str(fake.port)
	wc.ln_obs_password.text = password
	wc.apply_obs_fields()
	obs.sync_turn_stream_off_connection()
	var fields_saved: bool = s.obs_websocket_url == "127.0.0.1" and s.obs_websocket_port == fake.port \
		and s.obs_websocket_password == password and obs.has_connection_settings()
	# Live triggers while the toggle is off; kevin_channel_extras ON must not
	# enable any of them.
	s.kevin_channel_extras = true
	relay._reset_connection_state()
	relay._on_message(ready_frame)
	var bars0: Array[int] = _alert_child_ids()
	var started0: int = c.turn_stream_off_started
	var ignored0: int = c.turn_stream_off_ignored
	_relay_frame("power_up", _turn_off_body(), _slots_time(0), "smoke-turnoff-off-%d" % randi())
	var pu_ignored: bool = c.turn_stream_off_ignored == ignored0 + 1
	# The retired reward title: no gate to refuse it, it is simply not wired.
	# Give it time past its user lookup so a wrongly started countdown would show.
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Shut down stream", "smoke off"))
	await _obs_until(fake, func(): return c.turn_stream_off_started != started0, 1.0)
	var all_ignored: bool = c.turn_stream_off_ignored == ignored0 + 1
	var no_conn: bool = fake.connections == 0 and obs.connect_attempts == attempts0 and not obs.has_socket()
	var nothing_fired: bool = pu_ignored and all_ignored and c.turn_stream_off_started == started0 \
		and _new_alert_bars(bars0).is_empty() and fake.requests.is_empty() and obs.stop_stream_sent == 0
	_report("turn_stream_off_off_no_obs", listening and defaults_off and started_off and fields_saved and no_conn and nothing_fired,
		"fake_obs_listening=%s(port %d) toggles_default_off=%s no_connection_at_start=%s fields_saved=%s no_connection_with_fields=%s(connections %d attempts %d) live_powerup_reward_ignored=%s" % [
		listening, fake.port, defaults_off, started_off, fields_saved, no_conn, fake.connections, obs.connect_attempts - attempts0, nothing_fired])

	# --- Power-up toggle on at runtime: connects and authenticates; replayed /
	# stale triggers are refused ---
	_begin()
	RS.alert_scene.stop_streaming_duration_override = TURN_STREAM_OFF_TEST_DURATION_S
	wc.ck_turn_stream_off_power_up.button_pressed = true # click: toggled -> handler
	var connected: bool = await _obs_until(fake, func(): return obs.is_identified and fake.identified >= 1, 3.0)
	var refused0: int = c.turn_stream_off_refused
	started0 = c.turn_stream_off_started
	bars0 = _alert_child_ids()
	var sent0: int = obs.stop_stream_sent
	var req0: int = fake.requests.size()
	# Reconnect: the backlog after the cursor arrives before "ready".
	relay._reset_connection_state()
	# Power-up 1: replayed, its ts still fresh (redeemed just before the reconnect).
	_relay_frame("power_up", _turn_off_body(), _slots_time(0), "smoke-turnoff-replay-%d" % randi())
	# Power-up 2: replayed, its original ts 10 min old.
	_relay_frame("power_up", _turn_off_body(), _slots_time(-600), "smoke-turnoff-replay-old-%d" % randi())
	relay._on_message(ready_frame)
	relay._newest_ts = -1.0
	# Power-up 3: live, flagged backfill by nivek.
	_relay_frame("power_up", _turn_off_body({"backfill": true}), _slots_time(0), "smoke-turnoff-backfill-%d" % randi())
	relay._newest_ts = -1.0
	# Power-up 4: live, ts 2 min old. 5: no ts. 6: unparseable ts.
	_relay_frame("power_up", _turn_off_body(), _slots_time(-120), "smoke-turnoff-old-%d" % randi())
	_relay_frame("power_up", _turn_off_body(), "", "smoke-turnoff-no-ts-%d" % randi())
	_relay_frame("power_up", _turn_off_body(), "yesterday-ish", "smoke-turnoff-bad-ts-%d" % randi())
	var pu_refused: int = c.turn_stream_off_refused - refused0
	# Poll a little so a wrongly started countdown would show.
	await _obs_until(fake, func(): return c.turn_stream_off_started != started0, 0.3)
	var refused: int = c.turn_stream_off_refused - refused0
	# StopStream only ever follows a countdown: no countdown = nothing sent.
	var none_started: bool = c.turn_stream_off_started == started0 and _new_alert_bars(bars0).is_empty()
	var none_sent: bool = obs.stop_stream_sent == sent0 and fake.requests.size() == req0
	_report("turn_stream_off_replay_stale_skipped", connected and refused == 6 and pu_refused == 6 and none_started and none_sent,
		"obs_connected+identified=%s refused=%d/6 (Power-up: replay fresh ts, replay old ts, backfill, old ts, no ts, bad ts = %d/6) countdown_started=%s stop_stream_sent=%s" % [
		connected, refused, pu_refused, not none_started, not none_sent])

	# --- Bits come only through the Power-up: no Extension SKU, exact title ---
	_begin()
	started0 = c.turn_stream_off_started
	bars0 = _alert_child_ids()
	sent0 = obs.stop_stream_sent
	req0 = fake.requests.size()
	# kevin_channel_extras is still ON, so only an unmapped SKU / title is ignored.
	var no_sku_entry: bool = c.extension_effects.find("turn_stream_off") == null \
		and c.extension_effects.find(RSCustom.TURN_STREAM_OFF_POWER_UP) == null \
		and c.power_up_effects.find(RSCustom.TURN_STREAM_OFF_POWER_UP) != null
	for sku: String in ["turn_stream_off", RSCustom.TURN_STREAM_OFF_POWER_UP]:
		_relay_frame("extension", _turn_off_sku_body(sku), _slots_time(0), "smoke-turnoff-sku-%d" % randi())
	for title: String in ["turn stream off", "TURN STREAM OFF", " Turn Stream Off", "Turn Stream Off "]:
		_relay_frame("power_up", _turn_off_body({"power_up_title": title}), _slots_time(0), "smoke-turnoff-title-%d" % randi())
	# Nothing to wait for; poll a little so a wrongly started countdown would show.
	await _obs_until(fake, func(): return c.turn_stream_off_started != started0, 0.3)
	var none_from_sku: bool = c.turn_stream_off_started == started0 and _new_alert_bars(bars0).is_empty() \
		and obs.stop_stream_sent == sent0 and fake.requests.size() == req0
	_report("turn_stream_off_no_extension_sku", no_sku_entry and none_from_sku,
		"no_extension_entry+power_up_entry=%s extension_events_and_other_titles_started_nothing=%s" % [no_sku_entry, none_from_sku])

	# --- "Turn Stream Off" Power-up, fresh and live (envelope ts only):
	# countdown, then StopStream ---
	_begin()
	var pu_id := "smoke-turnoff-live-%d" % randi()
	var send_pu := func(): _relay_frame("power_up", _turn_off_body(), _slots_time(0), pu_id)
	var pr: Dictionary = await _turn_stream_off_fire_and_stop(fake, send_pu)
	var pu_text: String = pr["text"]
	var pu_wording: bool = pu_text.contains("RsoSmokeUser") and pu_text.contains("Turn Stream Off Power-up") \
		and _turn_stream_off_wording_ok(pu_text)
	var sfx: bool = RS.alert_scene.sfx_alert.stream != null \
		and RS.alert_scene.sfx_alert.stream.resource_path.ends_with("sfx_alert_digital_clock_bip.wav")
	# Same EventSub message id again (nivek re-sending it): paid_seen duplicate.
	var dup_before: int = c.paid_duplicates
	var started1: int = c.turn_stream_off_started
	_relay_frame("power_up", _turn_off_body(), _slots_time(0), pu_id)
	var pu_dedup: bool = c.paid_duplicates == dup_before + 1 and c.turn_stream_off_started == started1
	_report("turn_stream_off_power_up_stop_stream", pr["bar_up"] and pr["no_cancel"] and pu_wording and sfx and pr["stop"] and pu_dedup,
		"bar_shown=%s cancel_hidden=%s redeemer+powerup_wording=%s sfx=%s stop_stream_received=%s duplicate_id_skipped=%s" % [
		pr["bar_up"], pr["no_cancel"], pu_wording, sfx, pr["stop"], pu_dedup])

	# --- triggers while the countdown bar is up: one countdown, one StopStream ---
	_begin()
	RS.alert_scene.stop_streaming_duration_override = TURN_STREAM_OFF_OVERLAP_DURATION_S
	started0 = c.turn_stream_off_started
	var overlap0: int = c.turn_stream_off_overlapping
	bars0 = _alert_child_ids()
	sent0 = obs.stop_stream_sent
	req0 = fake.requests.size()
	_relay_frame("power_up", _turn_off_body(), _slots_time(0), "smoke-turnoff-first-%d" % randi())
	var first_up: bool = await _obs_until(fake, func(): return c.is_turn_stream_off_counting_down() and _new_alert_bars(bars0).size() == 1, 1.0)
	# A second and a third Power-up (new ids) while the bar is up.
	_relay_frame("power_up", _turn_off_body(), _slots_time(0), "smoke-turnoff-second-%d" % randi())
	_relay_frame("power_up", _turn_off_body(), _slots_time(0), "smoke-turnoff-third-%d" % randi())
	var overlapped: bool = await _obs_until(fake, func(): return c.turn_stream_off_overlapping >= overlap0 + 2, 1.0)
	var one_bar: bool = _new_alert_bars(bars0).size() == 1 and c.turn_stream_off_started == started0 + 1
	var got_stop: bool = await _obs_until(fake, func(): return fake.requests.size() > req0 and fake.responses_sent >= fake.requests.size(),
		TURN_STREAM_OFF_OVERLAP_DURATION_S + 2.0)
	# Give a second StopStream (there must be none) time to show up.
	await _obs_until(fake, func(): return fake.requests.size() > req0 + 1, 0.5)
	var one_stop: bool = got_stop and fake.requests.size() == req0 + 1 and obs.stop_stream_sent == sent0 + 1 \
		and not c.is_turn_stream_off_counting_down()
	RS.alert_scene.stop_streaming_duration_override = TURN_STREAM_OFF_TEST_DURATION_S
	_report("turn_stream_off_overlap_one_countdown", first_up and overlapped and one_bar and one_stop,
		"first_bar_up=%s overlapping_ignored=%d/2 one_bar_one_start=%s one_stop_stream=%s(requests +%d)" % [
		first_up, c.turn_stream_off_overlapping - overlap0, one_bar, one_stop, fake.requests.size() - req0])

	# --- the retired "Shut down stream" reward, kevin_channel_extras OFF ---
	_begin()
	s.kevin_channel_extras = false
	# Power-up toggle still on: the connection stays.
	var kept: bool = s.turn_stream_off_power_up_enabled and obs.is_identified and obs.has_socket()
	started0 = c.turn_stream_off_started
	bars0 = _alert_child_ids()
	sent0 = obs.stop_stream_sent
	req0 = fake.requests.size()
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Shut down stream", "smoke reward"))
	# Past its user lookup: a wrongly started countdown would show by then.
	await _obs_until(fake, func(): return c.turn_stream_off_started != started0, 1.0)
	var reward_silent: bool = c.turn_stream_off_started == started0 and _new_alert_bars(bars0).is_empty() \
		and obs.stop_stream_sent == sent0 and fake.requests.size() == req0
	var no_reward_toggle: bool = not ("ck_shut_down_stream_reward" in wc) and not ("shut_down_stream_reward_enabled" in s) \
		and c.reward_effects.find("Shut down stream") == null and c.kevin_reward_effects.find("Shut down stream") == null
	_report("turn_stream_off_reward_retired", kept and reward_silent and no_reward_toggle,
		"kevin_extras=%s connection_kept=%s reward_started_nothing=%s no_reward_toggle_or_entry=%s" % [
		s.kevin_channel_extras, kept, reward_silent, no_reward_toggle])

	# --- the Power-up with kevin_channel_extras OFF: still ends the stream ---
	_begin()
	var send_pu2 := func(): _relay_frame("power_up", _turn_off_body(), _slots_time(0), "smoke-turnoff-extras-off-%d" % randi())
	var pr2: Dictionary = await _turn_stream_off_fire_and_stop(fake, send_pu2)
	var pu2_wording: bool = (pr2["text"] as String).contains("RsoSmokeUser") and _turn_stream_off_wording_ok(pr2["text"])
	_report("turn_stream_off_power_up_extras_off", pr2["bar_up"] and pr2["no_cancel"] and pu2_wording and pr2["stop"],
		"kevin_extras=%s bar_shown=%s cancel_hidden=%s banner_text=%s stop_stream_received=%s" % [
		s.kevin_channel_extras, pr2["bar_up"], pr2["no_cancel"], pu2_wording, pr2["stop"]])

	# --- the toggle off again: disconnected ---
	_begin()
	wc.ck_turn_stream_off_power_up.button_pressed = false
	var closed: bool = await _obs_until(fake, func(): return not obs.has_socket() and not obs.is_identified and fake.open_peers() == 0, 1.5)
	_report("turn_stream_off_obs_disconnect", closed and not s.turn_stream_off_power_up_enabled,
		"socket_closed=%s fake_open_peers=%d" % [closed, fake.open_peers()])

	# --- secrets never logged ---
	_logger.capture_prints = false
	_logger.capture_all = false
	var lines: PackedStringArray = _logger.take_prints()
	lines.append_array(_logger.take_all())
	_begin()
	var leaks: PackedStringArray = []
	var saw_obs := false
	for line in lines:
		if line.contains(password) or line.contains(fake.expected_auth) or line.contains(fake.secret_b64):
			leaks.append(line.left(80))
		if line.contains("Sending StopStream") or line.contains("Authenticating"):
			saw_obs = true
	_report("turn_stream_off_no_secret_logged", leaks.is_empty() and saw_obs and fake.auth_failures == 0,
		"lines_checked=%d obs_lines_seen=%s leaks=%d auth_failures=%d" % [lines.size(), saw_obs, leaks.size(), fake.auth_failures])

	# --- restore ---
	fake.stop()
	obs.disconnect_obs()
	obs.tick_freq = saved_tick
	RS.alert_scene.stop_streaming_duration_override = 0.0
	wc.ln_obs_host.text = ""
	wc.ln_obs_port.text = ""
	wc.ln_obs_password.text = ""
	wc.apply_obs_fields()
	s.kevin_channel_extras = saved_extras
	NoOBSWS._log.set_enabled(saved_obs_log[0])
	NoOBSWS._log.debug = saved_obs_log[1]
	RSCustom._log.set_enabled(saved_custom_log[0])
	RSCustom._log.debug = saved_custom_log[1]
	_goal_relay_restore(saved_relay)
	_logger.take()


func _test_summary_start() -> void:
	_begin()
	RS.btn_floating_menu._on_btn_summary_start_pressed()
	await get_tree().process_frame
	var s = RS.summary_mng.summary
	var ok: bool = s != null and s.stream_start > 0
	_report("menu_summary_start", ok, "new summary stream_start=%s" % (s.stream_start if s else "<null>"))


## user_list_no_summary: the settings user list (pnl_rs_user_list) is populated
## at launch, by RSMain.start_everything -> pnl_settings.start -> reload_panels
## -> pnl_rs_user_list.start -> populate_user_button_list, which sorts with
## sort_by_points while RS.summary_mng.summary is still null (the summary only
## loads on "Save & Start Overlay"). With known users that used to raise
## "Invalid access to property or key 'user_interactions' on a base object of
## type 'Nil'" in RSSummaryMng.get_user_current_interactions for every
## comparison. The smoke data dir has no saved users, so the launch populate
## sorted nothing; this re-runs the same populate with in-memory users and the
## summary set back to null (the sorts then fall back to all-time
## global_interactions, higher first; user_list_sort_fallback has the details),
## then checks the values with a summary are the old
## ones (summary.user_interactions.get(user_id, null)). Restores the summary,
## the known users and the list afterwards.
func _test_user_list_no_summary() -> void:
	_begin()
	const NAME := "user_list_no_summary"
	const ID_A := 990000101 # global interactions, current entry in the test summary
	const ID_B := 990000102 # global interactions, no current entry
	const ID_C := 990000103 # no global interactions, no current entry
	var lst = RS.pnl_settings.get_node("%pnl_twitch_user_list")
	var mng: RSSummaryMng = RS.summary_mng
	var saved_summary: RSSummaryMng.RSSummary = mng.summary
	var saved_sort: Callable = lst.sort_func
	var users: Array[RSUser] = []
	for i: int in 3:
		var u := RSUser.new()
		u.user_id = [ID_A, ID_B, ID_C][i]
		u.username = "rso_smoke_list_%d" % i
		u.display_name = u.username
		users.append(u)
		RS.user_mng.known[u.user_id] = u
		RS.user_mng.username_to_user_id[u.username] = u.user_id
	users[0].global_interactions = RSUser.Interactions.new()
	users[0].global_interactions.messages_count = 1 # 3 points
	users[1].global_interactions = RSUser.Interactions.new()
	users[1].global_interactions.messages_count = 5 # 15 points

	# --- no summary: the launch path ---
	mng.summary = null
	_logger.take_all()
	_logger.capture_all = true
	lst.populate_user_button_list()
	var entries: Dictionary = {}
	for e: RSTwitchUserEntry in lst.entries_list:
		if e.user.user_id in [ID_A, ID_B, ID_C]:
			entries[e.user.user_id] = e
	var listed: bool = entries.size() == 3 and lst.entries_list.size() >= 3
	var nulls_ok := true
	# No summary: all-time fallback (pnl_rs_user_list._sort_all_time). All-time
	# points and messages are B (15 / 5) > A (3 / 1) > C (no global, 0), so
	# higher first with asc=true, reversed with asc=false, for both sorts.
	var fallback_ok := true
	var populated_order := PackedInt64Array()
	if listed:
		for u: RSUser in users:
			nulls_ok = nulls_ok and mng.get_user_current_interactions(u.user_id) == null \
				and u.current_interactions == null \
				and u.current_global_interactions == u.global_interactions
		for e: RSTwitchUserEntry in lst.entries_list:
			if e.user.user_id in [ID_A, ID_B, ID_C]:
				populated_order.append(e.user.user_id)
		fallback_ok = populated_order == PackedInt64Array([ID_B, ID_A, ID_C])
		var desc: Array[int] = [ID_B, ID_A, ID_C]
		for x: int in desc:
			for y: int in desc:
				for asc: bool in [true, false]:
					var want: bool = desc.find(x) < desc.find(y) if asc else desc.find(x) > desc.find(y)
					fallback_ok = fallback_ok \
						and lst.sort_by_points(entries[x], entries[y], asc) == want \
						and lst.sort_by_messages(entries[x], entries[y], asc) == want
	_logger.capture_all = false
	var logged := _logger.take_all()
	var errors := PackedStringArray()
	var nil_access := 0
	for line: String in logged:
		if line.contains("'user_interactions'"):
			nil_access += 1
		if not line.begins_with("WARNING"):
			errors.append(line)
	var errs_no_summary := _logger.take() # script errors, checked here so they name this half

	# --- with a summary: same values as before the guard ---
	var test_summary := RSSummaryMng.RSSummary.new()
	var inter_a := RSUser.Interactions.new()
	inter_a.messages_count = 10 # 30 points; with global: 33
	test_summary.user_interactions[ID_A] = inter_a
	mng.summary = test_summary
	var same_values := true
	for u: RSUser in users:
		same_values = same_values \
			and mng.get_user_current_interactions(u.user_id) == test_summary.user_interactions.get(u.user_id, null)
	same_values = same_values and mng.get_user_current_interactions(ID_A) == inter_a \
		and mng.get_user_current_interactions(ID_B) == null and mng.get_user_current_interactions(ID_C) == null
	var a_points: int = users[0].current_global_interactions.global_points if users[0].current_global_interactions else -1
	var b_points: int = users[1].current_global_interactions.global_points if users[1].current_global_interactions else -1
	var sort_with := false
	if listed:
		var ea: RSTwitchUserEntry = entries[ID_A]
		var eb: RSTwitchUserEntry = entries[ID_B]
		var ec: RSTwitchUserEntry = entries[ID_C]
		sort_with = a_points == 33 and b_points == 15 \
			and lst.sort_by_points(ea, eb, true) and not lst.sort_by_points(ea, eb, false) \
			and not lst.sort_by_points(eb, ea, true) and lst.sort_by_points(eb, ea, false) \
			and not lst.sort_by_points(ea, ec, true) and not lst.sort_by_points(ec, ea, false) \
			and lst.sort_by_messages(ea, eb, true) and not lst.sort_by_messages(ea, ec, true) \
			and users[2].current_global_interactions == null

	# --- restore ---
	mng.summary = saved_summary
	for u: RSUser in users:
		RS.user_mng.known.erase(u.user_id)
		RS.user_mng.username_to_user_id.erase(u.username)
	lst.populate_user_button_list()
	if saved_sort.is_valid():
		lst.sort_func = saved_sort
	await get_tree().process_frame
	var restored: bool = mng.summary == saved_summary
	for e: RSTwitchUserEntry in lst.entries_list:
		if e.user.user_id in [ID_A, ID_B, ID_C]:
			restored = false

	var ok: bool = listed and nulls_ok and fallback_ok and errors.is_empty() and nil_access == 0 \
		and errs_no_summary.is_empty() and same_values and sort_with and restored
	_report(NAME, ok,
		"listed=%s null_without_summary=%s sort_all_time_fallback=%s(populated %s) errors_no_summary=%d%s nil_user_interactions=%d same_values_with_summary=%s sort_with_summary=%s(a=%d b=%d) restored=%s" % [
		listed, nulls_ok, fallback_ok, populated_order, errors.size() + errs_no_summary.size(),
		"" if errors.is_empty() and errs_no_summary.is_empty() else " (first: %s)" % (errors[0] if not errors.is_empty() else errs_no_summary[0]),
		nil_access, same_values, sort_with, a_points, b_points, restored])


## user_list_sort_fallback: with RS.summary_mng.summary == null (before "Save &
## Start Overlay") pnl_rs_user_list.sort_by_points / sort_by_messages sort by the
## users' saved all-time global_interactions (global_points / messages_count; no
## global_interactions = 0), higher first while ascendent is true, lower first
## when false, and equal values always by username ascending (then user_id) in
## both directions. Checked on the comparators (every pair, both directions, a
## null entry and an entry with no user) and on the real list (populate, the
## right-click order toggle, switching to the messages sort). Then, with a test
## summary whose per-stream order differs from the all-time one, the summary
## comparisons are unchanged (per-stream values, equal values compare false
## both ways, no username tiebreak). In-memory users only; restores the
## summary, known users, the list, sort_func and order_ascendant.
func _test_user_list_sort_fallback() -> void:
	_begin()
	const NAME := "user_list_sort_fallback"
	# index: username, all-time messages / commands (points = 3*msg + 2*cmd)
	var IDS: Array[int] = [990000201, 990000202, 990000203, 990000204, 990000205]
	var NAMES: Array[String] = ["rso_smoke_sort_b", "rso_smoke_sort_a", "rso_smoke_sort_c",
		"rso_smoke_sort_d", "rso_smoke_sort_0"]
	var lst = RS.pnl_settings.get_node("%pnl_twitch_user_list")
	var mng: RSSummaryMng = RS.summary_mng
	var saved_summary: RSSummaryMng.RSSummary = mng.summary
	var saved_sort: Callable = lst.sort_func
	var saved_order: bool = lst.order_ascendant
	var users: Array[RSUser] = []
	for i: int in IDS.size():
		var u := RSUser.new()
		u.user_id = IDS[i]
		u.username = NAMES[i]
		u.display_name = u.username
		users.append(u)
		RS.user_mng.known[u.user_id] = u
		RS.user_mng.username_to_user_id[u.username] = u.user_id
	var B: int = IDS[0]
	var A: int = IDS[1]
	var C: int = IDS[2]
	var D: int = IDS[3]
	var Z: int = IDS[4]
	users[0].global_interactions = RSUser.Interactions.new()
	users[0].global_interactions.messages_count = 2 # 6 points (ties with a)
	users[1].global_interactions = RSUser.Interactions.new()
	users[1].global_interactions.messages_count = 2 # 6 points (ties with b)
	users[2].global_interactions = RSUser.Interactions.new()
	users[2].global_interactions.messages_count = 1
	users[2].global_interactions.commands_count = 10 # 3 + 20 = 23 points
	# users[3] (d): no global_interactions at all -> 0 / 0
	users[4].global_interactions = RSUser.Interactions.new() # "0": all zero, ties with d
	# Expected all-time orders (usernames: "..._0" < "..._a" < "..._b" < "..._c" < "..._d").
	var want_points_desc: Array[int] = [C, A, B, Z, D]
	var want_points_asc: Array[int] = [Z, D, A, B, C]
	var want_msgs_desc: Array[int] = [A, B, C, Z, D]
	var want_msgs_asc: Array[int] = [Z, D, C, A, B]

	# --- no summary: comparators ---
	mng.summary = null
	_logger.take_all()
	_logger.capture_all = true
	lst.order_ascendant = true
	lst.populate_user_button_list()
	var entries: Dictionary = {}
	for e: RSTwitchUserEntry in lst.entries_list:
		if e.user.user_id in IDS:
			entries[e.user.user_id] = e
	var listed: bool = entries.size() == IDS.size()
	var cmp_ok := listed
	var consistent := listed
	if listed:
		var mine: Array = []
		for id: int in IDS:
			mine.append(entries[id])
		var cases := [
			[lst.sort_by_points, true, want_points_desc], [lst.sort_by_points, false, want_points_asc],
			[lst.sort_by_messages, true, want_msgs_desc], [lst.sort_by_messages, false, want_msgs_asc],
		]
		for c: Array in cases:
			var f: Callable = c[0]
			var asc: bool = c[1]
			var want: Array[int] = c[2]
			var sorted: Array = mine.duplicate()
			sorted.sort_custom(f.bind(asc))
			var got: Array[int] = []
			for e: RSTwitchUserEntry in sorted:
				got.append(e.user.user_id)
			cmp_ok = cmp_ok and got == want
			# strict total order: never both ways, exactly one way for x != y,
			# and it agrees with the expected order
			for x: int in IDS:
				for y: int in IDS:
					var xy: bool = f.call(entries[x], entries[y], asc)
					var yx: bool = f.call(entries[y], entries[x], asc)
					consistent = consistent and (not (xy or yx) if x == y else (xy != yx)) \
						and xy == (want.find(x) < want.find(y))
	# null entry / entry without a user count as 0 with an empty name: no error
	var no_user: RSTwitchUserEntry = RSGlobals.btn_user_pack.instantiate()
	var null_safe := true
	for asc: bool in [true, false]:
		for f: Callable in [lst.sort_by_points, lst.sort_by_messages]:
			null_safe = null_safe and not f.call(null, null, asc) and not f.call(no_user, no_user, asc)
			if listed:
				# "" sorts before every name among the zeros, and both lose to c's > 0
				null_safe = null_safe and f.call(null, entries[Z], asc) and not f.call(entries[Z], null, asc) \
					and f.call(no_user, entries[D], asc) \
					and f.call(entries[C], null, asc) == asc
	no_user.free()

	# --- no summary: the real list (populate, right-click toggle, messages) ---
	var list_order := func() -> Array[int]:
		var out: Array[int] = []
		for e: RSTwitchUserEntry in lst.entries_list:
			if e.user.user_id in IDS:
				out.append(e.user.user_id)
		return out
	var list_ok: bool = list_order.call() == want_points_desc
	lst.order_ascendant = false # what the right-click on btn_sort does
	list_ok = list_ok and list_order.call() == want_points_asc
	lst.sort_func = lst.sort_by_messages
	list_ok = list_ok and list_order.call() == want_msgs_asc
	lst.order_ascendant = true
	list_ok = list_ok and list_order.call() == want_msgs_desc
	_logger.capture_all = false
	var logged := _logger.take_all()
	var errors := PackedStringArray()
	for line: String in logged:
		if not line.begins_with("WARNING"):
			errors.append(line)
	var errs_no_summary := _logger.take()

	# --- with a summary: per-stream values, unchanged rules ---
	var test_summary := RSSummaryMng.RSSummary.new()
	var inter_d := RSUser.Interactions.new()
	inter_d.messages_count = 20 # d: 60 points / 20 messages this stream (all-time 0)
	test_summary.user_interactions[D] = inter_d
	var inter_z := RSUser.Interactions.new()
	inter_z.messages_count = 10 # "0": 30 points / 10 messages
	test_summary.user_interactions[Z] = inter_z
	mng.summary = test_summary
	var with_ok := false
	if listed:
		var ea: RSTwitchUserEntry = entries[A]
		var eb: RSTwitchUserEntry = entries[B]
		var ec: RSTwitchUserEntry = entries[C]
		var ed: RSTwitchUserEntry = entries[D]
		var ez: RSTwitchUserEntry = entries[Z]
		# points: d 60 > "0" 30 > c 23 > a 6 == b 6 (all-time would put c first)
		with_ok = lst.sort_by_points(ed, ez, true) and lst.sort_by_points(ez, ec, true) \
			and lst.sort_by_points(ec, ea, true) and not lst.sort_by_points(ec, ed, true) \
			and lst.sort_by_points(ec, ed, false) and not lst.sort_by_points(ed, ec, false) \
			and not lst.sort_by_points(ea, eb, true) and not lst.sort_by_points(eb, ea, true) \
			and not lst.sort_by_points(ea, eb, false) and not lst.sort_by_points(eb, ea, false)
		# messages: d 20 > "0" 10 > a 2 == b 2 > c 1
		with_ok = with_ok and lst.sort_by_messages(ed, ez, true) and lst.sort_by_messages(ez, ea, true) \
			and lst.sort_by_messages(ea, ec, true) and not lst.sort_by_messages(ec, ea, true) \
			and lst.sort_by_messages(ec, ea, false) \
			and not lst.sort_by_messages(ea, eb, true) and not lst.sort_by_messages(eb, ea, true)

	# --- restore ---
	mng.summary = saved_summary
	for u: RSUser in users:
		RS.user_mng.known.erase(u.user_id)
		RS.user_mng.username_to_user_id.erase(u.username)
	lst.order_ascendant = saved_order
	lst.populate_user_button_list()
	if saved_sort.is_valid():
		lst.sort_func = saved_sort
	await get_tree().process_frame
	var restored: bool = mng.summary == saved_summary and lst.order_ascendant == saved_order
	for e: RSTwitchUserEntry in lst.entries_list:
		if e.user.user_id in IDS:
			restored = false

	var ok: bool = listed and cmp_ok and consistent and null_safe and list_ok \
		and errors.is_empty() and errs_no_summary.is_empty() and with_ok and restored
	_report(NAME, ok,
		"listed=%s comparators=%s strict_order=%s null_safe=%s list(populate/toggle/messages)=%s errors_no_summary=%d%s with_summary_unchanged=%s restored=%s" % [
		listed, cmp_ok, consistent, null_safe, list_ok, errors.size() + errs_no_summary.size(),
		"" if errors.is_empty() and errs_no_summary.is_empty() else " (first: %s)" % (errors[0] if not errors.is_empty() else errs_no_summary[0]),
		with_ok, restored])


func _test_menu_nuke() -> void:
	_begin()
	RS.btn_floating_menu._on_btn_beans_pressed()
	await _until(func(): return _bodies() > 0, 2.0)
	var before := _bodies()
	RS.btn_floating_menu._on_btn_nuke_pressed()
	await get_tree().process_frame
	var nuking: bool = RS.physic_scene.is_nuking
	# alert sfx (~1.3 s), then boom + bodies freed.
	var cleared: bool = await _until(func(): return RS.physic_scene.bodies.get_child_count() == 0, 6.0)
	var fire: bool = RS.physic_scene.get_node("%fire").visible
	var laser_gone: bool = not is_instance_valid(RS.physic_scene.laser_scene) or RS.physic_scene.laser_scene.is_queued_for_deletion()
	_report("menu_nuke", nuking and cleared and laser_gone, "is_nuking=%s bodies %d -> %d fire_shown=%s laser_freed=%s" % [
		nuking, before, RS.physic_scene.bodies.get_child_count(), fire, laser_gone])


# ============================ viewer thanks ===================================
# RSThanks (RS.thanks): banners are shortened with RSThanks.seconds_override.
# Each check saves the thanks_* settings it changes and restores them.

## Live thanks banners: CanvasLayers in RSThanks.THANKS_GROUP not being freed.
func _thanks_layers() -> Array[Node]:
	var out: Array[Node] = []
	for n in get_tree().get_nodes_in_group(RSThanks.THANKS_GROUP):
		if not n.is_queued_for_deletion():
			out.append(n)
	return out


func _thanks_idle(timeout_s: float = 10.0) -> bool:
	return await _until(func(): return not RS.thanks.queue.is_busy() and _thanks_layers().is_empty(), timeout_s)


func _thanks_save() -> Dictionary:
	var s: RSSettings = RS.settings
	return {"thanks_enabled": s.thanks_enabled, "thanks_position": s.thanks_position,
		"thanks_duration_s": s.thanks_duration_s, "thanks_min_bits": s.thanks_min_bits,
		"thanks_slots_enabled": s.thanks_slots_enabled, "thanks_redemptions_enabled": s.thanks_redemptions_enabled,
		"kevin_channel_extras": s.kevin_channel_extras}


func _thanks_restore(saved: Dictionary) -> void:
	for k: String in saved:
		RS.settings.set(k, saved[k])
	RS.thanks.seconds_override = 0.0
	RS.thanks.free_repeat_s = RSThanks.FREE_REPEAT_S
	RS.thanks._free_last_ms.clear()


# ======================= custom media store (M5 Task 1) ========================
# RSCustomMedia (classes/RSCustomMedia.gd, no class_name) on a scratch
# RSSettings and a scratch media folder in the smoke data dir; RS.settings and
# user://custom_media/ are only read (the gate check also tries RS.custom_media,
# which must refuse with the default settings and create nothing). Source files
# are the procedural fixtures in tests/fixtures/custom_media/ (generated with
# ffmpeg from sine tones / testsrc, see its README; no downloads), copied into a
# scratch source folder first, then imported from their absolute path as a file
# dialog would give it.
const CustomMedia := preload("res://classes/RSCustomMedia.gd")
const CustomMediaPlayerScript := preload("res://classes/RSCustomMediaPlayer.gd")
const CM_FIXTURES := "res://tests/fixtures/custom_media/"
const CM_ROOT := "user://smoke_custom_media"
const CM_SRC := "user://smoke_custom_media_src"
## The exact conversion command every refused extension must name (ROADMAP M5).
const CM_FFMPEG := "ffmpeg -i input.mp4 -q:v 6 -q:a 6 -g:v 64 output.ogv"
## fixture -> [kind, the stream class load_stream must return]
const CM_FORMATS := {
	"tone_440hz.wav": ["audio", "AudioStreamWAV"],
	"tone_660hz.ogg": ["audio", "AudioStreamOggVorbis"],
	"tone_880hz.mp3": ["audio", "AudioStreamMP3"],
	"testsrc_64x48.ogv": ["video", "VideoStreamTheora"],
}


## Empty scratch media and source folders (in the smoke data dir).
func _cm_reset_dirs() -> bool:
	for d: String in [CM_ROOT, CM_SRC]:
		_cm_rmdir(d)
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(d))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(CM_ROOT)) # the store creates it itself
	return _in_smoke_dir(ProjectSettings.globalize_path(CM_ROOT)) and _in_smoke_dir(ProjectSettings.globalize_path(CM_SRC))


func _cm_rmdir(dir: String) -> void:
	var da := DirAccess.open(dir)
	if da == null:
		return
	for f: String in da.get_files():
		DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join(f)))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(dir))


## Copies a fixture into the scratch source folder as `as_name` (default: same
## name); returns its absolute OS path.
func _cm_source(fixture: String, as_name: String = "") -> String:
	var path := CM_SRC.path_join(as_name if not as_name.is_empty() else fixture)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_buffer(FileAccess.get_file_as_bytes(CM_FIXTURES + fixture))
		f.close()
	return ProjectSettings.globalize_path(path)


## Writes `bytes` into the scratch source folder; returns its absolute OS path.
func _cm_source_bytes(file_name: String, bytes: PackedByteArray) -> String:
	var path := CM_SRC.path_join(file_name)
	var f := FileAccess.open(path, FileAccess.WRITE)
	if f != null:
		f.store_buffer(bytes)
		f.close()
	return ProjectSettings.globalize_path(path)


func _cm_files() -> PackedStringArray:
	var da := DirAccess.open(CM_ROOT)
	return da.get_files() if da != null else PackedStringArray()


## Copyright agreement gate: RS.settings starts with the agreement off and no
## entries, RS.custom_media is wired to save, nothing created user://custom_media
## at launch, and RS.custom_media refuses an import (folder still absent). On a
## scratch store: refused while custom_media_copyright_agreed is false (code
## not_agreed, message names the copyright agreement, nothing copied, registry
## empty, no media folder), accepted once it is true.
func _test_custom_media_agreement_gate() -> void:
	_begin()
	const NAME := "custom_media_agreement_gate"
	if not _cm_reset_dirs():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var defaults: bool = RS.settings.custom_media_copyright_agreed == false and RS.settings.custom_media_entries.is_empty()
	var wired: bool = RS.custom_media != null and RS.custom_media.persist.is_valid() and RS.custom_media.root == CustomMedia.DEFAULT_ROOT
	var real_dir := ProjectSettings.globalize_path(CustomMedia.DEFAULT_ROOT)
	var no_dir_at_launch: bool = not DirAccess.dir_exists_absolute(real_dir)
	var src := _cm_source("tone_440hz.wav")
	var r_real: Dictionary = RS.custom_media.import_file(src)
	var real_refused: bool = not r_real.ok and r_real.code == CustomMedia.E_NOT_AGREED \
		and RS.settings.custom_media_entries.is_empty() and not DirAccess.dir_exists_absolute(real_dir)
	var s := RSSettings.new()
	var store := CustomMedia.new(s, CM_ROOT)
	var r1: Dictionary = store.import_file(src, "Gate tone")
	var refused: bool = not r1.ok and r1.code == CustomMedia.E_NOT_AGREED and str(r1.error).contains("copyright") \
		and s.custom_media_entries.is_empty() and _cm_files().is_empty()
	s.custom_media_copyright_agreed = true
	var r2: Dictionary = store.import_file(src, "Gate tone")
	var accepted: bool = r2.ok and s.custom_media_entries.size() == 1 and r2.entry.get("name") == "Gate tone" \
		and FileAccess.file_exists(store.absolute_path(r2.entry))
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, defaults and wired and no_dir_at_launch and real_refused and refused and accepted,
		"defaults_off_empty=%s rs_store_wired=%s no_folder_at_launch=%s rs_store_refused=%s(%s) refused_until_agreed=%s(%s) accepted_after=%s(%s)" % [
		defaults, wired, no_dir_at_launch, real_refused, r_real.code, refused, r1.code, accepted, r2.get("error", "")])


## Every supported format imports and loads with Godot 4.6's runtime loaders
## into a non-null playable stream: .wav -> AudioStreamWAV, .ogg ->
## AudioStreamOggVorbis, .mp3 -> AudioStreamMP3 (each with a length > 0, a
## playback instance, and an AudioStreamPlayer that starts playing it), .ogv ->
## VideoStreamTheora pointing at the copy in the media folder, which a
## VideoStreamPlayer plays (is_playing, video texture). Kind and file extension
## are stored per entry.
func _test_custom_media_formats_load() -> void:
	_begin()
	const NAME := "custom_media_formats_load"
	if not _cm_reset_dirs():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var store := CustomMedia.new(s, CM_ROOT)
	var probe := Node.new()
	probe.name = &"smoke_custom_media_probe"
	add_child(probe)
	var bad: PackedStringArray = []
	for fixture: String in CM_FORMATS:
		var want_kind: String = CM_FORMATS[fixture][0]
		var want_class: String = CM_FORMATS[fixture][1]
		var r: Dictionary = store.import_file(_cm_source(fixture))
		if not r.ok:
			bad.append("%s import: %s" % [fixture, r.error])
			continue
		var entry: Dictionary = r.entry
		if entry.kind != want_kind or str(entry.file).get_extension() != fixture.get_extension():
			bad.append("%s stored as kind=%s file=%s" % [fixture, entry.kind, entry.file])
		var stream: Resource = store.load_stream(str(entry.id))
		if stream == null or stream.get_class() != want_class:
			bad.append("%s loaded %s, want %s" % [fixture, stream.get_class() if stream else "null", want_class])
			continue
		if want_kind == "audio":
			var a := stream as AudioStream
			var pb: AudioStreamPlayback = a.instantiate_playback()
			var player := AudioStreamPlayer.new()
			probe.add_child(player)
			player.stream = a
			player.play()
			var playing: bool = player.playing or player.has_stream_playback()
			player.stop()
			player.queue_free()
			if not (a.get_length() > 0.0 and pb != null and playing):
				bad.append("%s length=%.3f playback=%s playing=%s" % [fixture, a.get_length(), pb != null, playing])
		else:
			var v := stream as VideoStreamTheora
			var file_ok: bool = v.file == store.absolute_path(entry)
			var vp := VideoStreamPlayer.new()
			probe.add_child(vp)
			vp.stream = v
			vp.play()
			var plays: bool = await _until(func(): return vp.is_playing(), 2.0)
			var tex: bool = vp.get_video_texture() != null
			vp.stop()
			vp.queue_free()
			if not (file_ok and plays and tex):
				bad.append("%s file_in_media_folder=%s playing=%s texture=%s" % [fixture, file_ok, plays, tex])
	await _physics_frames(2)
	probe.queue_free()
	var count_ok: bool = s.custom_media_entries.size() == CM_FORMATS.size() and _cm_files().size() == CM_FORMATS.size()
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, bad.is_empty() and count_ok,
		"formats=%d entries=%d files=%d problems=[%s]" % [CM_FORMATS.size(), s.custom_media_entries.size(), _cm_files().size(), " | ".join(bad)])


## Refused extensions (.mp4 .mov .webm .mkv .avi .flac .m4a .opus, an upper
## case .MP4 and no extension) fail with code unsupported_extension and an
## error holding the exact ffmpeg .ogv command; audio formats also get an .ogg
## command. Wrong contents behind a supported extension are refused too (a WAV
## named .ogv, a Theora video named .ogg, junk named .mp3). Nothing is copied
## and the registry stays empty.
func _test_custom_media_unsupported() -> void:
	_begin()
	const NAME := "custom_media_unsupported_ffmpeg_hint"
	if not _cm_reset_dirs():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var store := CustomMedia.new(s, CM_ROOT)
	var bad: PackedStringArray = []
	var junk := "not really media".to_utf8_buffer()
	for file_name: String in ["clip.mp4", "clip.mov", "clip.webm", "clip.mkv", "clip.avi", "song.flac", "song.m4a", "song.opus", "LOUD.MP4", "noext"]:
		var r: Dictionary = store.import_file(_cm_source_bytes(file_name, junk))
		var ok: bool = not r.ok and r.code == CustomMedia.E_UNSUPPORTED and str(r.error).contains(CM_FFMPEG)
		if file_name.get_extension() in ["flac", "m4a", "opus"]:
			ok = ok and str(r.error).contains("output.ogg")
		if not ok:
			bad.append("%s -> %s %s" % [file_name, r.code, str(r.error).left(60)])
	var mismatched := {
		"wav_named.ogv": _cm_source("tone_440hz.wav", "wav_named.ogv"),
		"video_named.ogg": _cm_source("testsrc_64x48.ogv", "video_named.ogg"),
		"junk.mp3": _cm_source_bytes("junk.mp3", junk),
		"junk.wav": _cm_source_bytes("junk.wav", junk),
	}
	for label: String in mismatched:
		var r: Dictionary = store.import_file(mismatched[label])
		if r.ok or r.code != CustomMedia.E_BAD_HEADER:
			bad.append("%s -> ok=%s code=%s" % [label, r.ok, r.code])
	var rename_hint: bool = str(store.import_file(mismatched["video_named.ogg"]).error).contains(".ogv")
	var nothing: bool = s.custom_media_entries.is_empty() and _cm_files().is_empty()
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, bad.is_empty() and rename_hint and nothing,
		"problems=[%s] theora_as_ogg_says_ogv=%s nothing_copied=%s" % [" | ".join(bad), rename_hint, nothing])


## Paths and names: relative sources ("../evil.wav"), sources with a ".."
## segment, missing and empty files are refused (nothing copied). Generated
## file names are sanitized ("Loud Tone!!.WAV" -> loud_tone.wav), never collide
## (a second import -> loud_tone_2.wav; a stray loud_tone_3.wav already in the
## folder is skipped -> loud_tone_4.wav) and never a Windows device name
## (CON.wav -> media_con.wav). is_safe_file_name refuses traversal, separators,
## drive letters, absolute paths and upper case. Hand-edited registry entries
## pointing outside the folder ("../evil.wav", an absolute path), with a kind
## that doesn't match, or whose file is missing or empty: validate_entry says
## why, load_stream returns null, and remove_entry drops the entry without
## touching the decoy file outside the media folder.
func _test_custom_media_path_guard() -> void:
	_begin()
	const NAME := "custom_media_path_guard"
	if not _cm_reset_dirs():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var store := CustomMedia.new(s, CM_ROOT)
	var bad: PackedStringArray = []
	var good_src := _cm_source("tone_440hz.wav")
	var refusals := {
		"../evil.wav": CustomMedia.E_BAD_PATH,
		"..\\evil.wav": CustomMedia.E_BAD_PATH,
		"evil.wav": CustomMedia.E_BAD_PATH,
		good_src.get_base_dir().path_join("../smoke_custom_media_src/tone_440hz.wav"): CustomMedia.E_BAD_PATH,
		ProjectSettings.globalize_path(CM_SRC).path_join("missing.wav"): CustomMedia.E_MISSING,
		_cm_source_bytes("empty.wav", PackedByteArray()): CustomMedia.E_EMPTY,
	}
	for src: String in refusals:
		var r: Dictionary = store.import_file(src)
		if r.ok or r.code != refusals[src]:
			bad.append("%s -> ok=%s code=%s want %s" % [src.get_file(), r.ok, r.code, refusals[src]])
	var refused_nothing: bool = s.custom_media_entries.is_empty() and _cm_files().is_empty()

	# Sanitized, collision-free names.
	var loud := _cm_source("tone_440hz.wav", "Loud Tone!!.WAV")
	var n1: Dictionary = store.import_file(loud, "  Loud\ttone  ")
	var n2: Dictionary = store.import_file(loud)
	var stray := FileAccess.open(CM_ROOT.path_join("loud_tone_3.wav"), FileAccess.WRITE)
	if stray != null:
		stray.store_buffer(FileAccess.get_file_as_bytes(CM_FIXTURES + "tone_440hz.wav"))
		stray.close()
	var n3: Dictionary = store.import_file(loud)
	var con: Dictionary = store.import_file(_cm_source("tone_440hz.wav", "CON.wav"))
	var names_ok: bool = n1.ok and n1.entry.file == "loud_tone.wav" and n1.entry.name == "Loud tone" \
		and n2.ok and n2.entry.file == "loud_tone_2.wav" and n2.entry.name == "Loud Tone!!" \
		and n3.ok and n3.entry.file == "loud_tone_4.wav" and con.ok and con.entry.file == "media_con.wav"
	var unsafe_refused := true
	for f: String in ["../evil.wav", "..\\evil.wav", "/etc/evil.wav", "C:\\evil.wav", "c:evil.wav", "sub/x.wav",
			"", "x.mp4", "UPPER.wav", "nul.wav", "x.wav.part", "..wav", ".wav"]:
		if CustomMedia.is_safe_file_name(f):
			unsafe_refused = false
			bad.append("is_safe_file_name accepted '%s'" % f)
	var safe_ok: bool = CustomMedia.is_safe_file_name("loud_tone_2.wav") and CustomMedia.is_safe_file_name("clip-1.ogv")

	# Hand-edited entries. The decoy sits where "../evil.wav" would resolve.
	var decoy := "user://evil.wav"
	var decoy_abs := ProjectSettings.globalize_path(decoy)
	var df := FileAccess.open(decoy, FileAccess.WRITE)
	if df != null:
		df.store_buffer(FileAccess.get_file_as_bytes(CM_FIXTURES + "tone_440hz.wav"))
		df.close()
	var empty_f := FileAccess.open(CM_ROOT.path_join("hollow.wav"), FileAccess.WRITE)
	if empty_f != null:
		empty_f.close()
	var injected: Array[Dictionary] = [
		{"id": "evil_rel", "name": "x", "kind": "audio", "file": "../evil.wav"},
		{"id": "evil_abs", "name": "x", "kind": "audio", "file": decoy_abs},
		{"id": "evil_kind", "name": "x", "kind": "audio", "file": "loud_tone.ogv"},
		{"id": "gone", "name": "x", "kind": "audio", "file": "never_imported.wav"},
		{"id": "hollow", "name": "x", "kind": "audio", "file": "hollow.wav"},
		{"id": "no_file_key", "name": "x", "kind": "audio"},
	]
	var entries: Array[Dictionary] = s.custom_media_entries.duplicate()
	entries.append_array(injected)
	s.custom_media_entries = entries
	for e: Dictionary in injected:
		var why: String = store.validate_entry(e)
		var stream: Resource = store.load_stream(str(e.id))
		if why.is_empty() or stream != null:
			bad.append("entry %s: validate='%s' loaded=%s" % [e.id, why, stream != null])
	var abs_blank: bool = store.absolute_path(injected[0]).is_empty() and store.absolute_path(injected[1]).is_empty()
	for e: Dictionary in injected:
		var r: Dictionary = store.remove_entry(str(e.id))
		if not r.ok:
			bad.append("remove %s: %s" % [e.id, r.error])
	var decoy_kept: bool = FileAccess.file_exists(decoy)
	var only_good_left: bool = s.custom_media_entries.size() == 4
	DirAccess.remove_absolute(decoy_abs)
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, bad.is_empty() and refused_nothing and names_ok and unsafe_refused and safe_ok and abs_blank and decoy_kept and only_good_left,
		"refused_nothing_copied=%s sanitized_unique_names=%s(%s,%s,%s,%s) unsafe_names_refused=%s safe_names_ok=%s traversal_paths_blank=%s decoy_untouched=%s injected_removed=%s problems=[%s]" % [
		refused_nothing, names_ok, n1.entry.get("file", n1.error), n2.entry.get("file", n2.error), n3.entry.get("file", n3.error),
		con.entry.get("file", con.error), unsafe_refused, safe_ok, abs_blank, decoy_kept, only_good_left, " | ".join(bad)])


## Persistence and removal: imports on a scratch RSSettings saved after each
## change (persist -> ResourceSaver to a temp .tres in the smoke data dir);
## reloaded from disk, the agreement and every entry (id, name, kind, file) are
## there and a fresh store on the reloaded settings plays them; removing one
## deletes its file and its entry (on disk too), the other stays; an unknown id
## is refused. A fresh RSSettings saves no custom_media key at all, so an
## untouched install's settings.tres (and the upgrade fixtures) gain no lines.
func _test_custom_media_persist_remove() -> void:
	_begin()
	const NAME := "custom_media_persist_remove"
	var tres := ProjectSettings.globalize_path("user://smoke_custom_media_settings.tres")
	var fresh_tres := ProjectSettings.globalize_path("user://smoke_custom_media_fresh.tres")
	if not _cm_reset_dirs() or not _in_smoke_dir(tres):
		_report(NAME, false, "scratch paths not in the smoke data dir")
		return
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	s.thanks_min_bits = 41 # an unrelated value that must survive too
	var saves := [0]
	var persist := func() -> void:
		if ResourceSaver.save(s, tres) == OK:
			saves[0] += 1
	var store := CustomMedia.new(s, CM_ROOT, persist)
	var a: Dictionary = store.import_file(_cm_source("tone_660hz.ogg"), "Honk")
	var v: Dictionary = store.import_file(_cm_source("testsrc_64x48.ogv"), "Clip")
	var text := FileAccess.get_file_as_string(tres)
	var written: bool = a.ok and v.ok and saves[0] == 2 and text.contains("custom_media_copyright_agreed = true") \
		and text.contains("custom_media_entries") and text.contains(str(a.entry.file))
	var re := ResourceLoader.load(tres, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var reloaded: bool = re != null and re.custom_media_copyright_agreed and re.thanks_min_bits == 41 \
		and re.custom_media_entries.size() == 2 \
		and var_to_str(re.custom_media_entries[0]) == var_to_str(a.entry) \
		and var_to_str(re.custom_media_entries[1]) == var_to_str(v.entry)
	var store2 := CustomMedia.new(re, CM_ROOT)
	var plays: bool = re != null and store2.load_stream(str(a.entry.get("id", ""))) is AudioStreamOggVorbis \
		and store2.load_stream(str(v.entry.get("id", ""))) is VideoStreamTheora
	var audio_path: String = store.absolute_path(a.entry) if a.ok else ""
	var rm: Dictionary = store.remove_entry(str(a.entry.get("id", "")))
	var re2 := ResourceLoader.load(tres, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var removed: bool = rm.ok and not audio_path.is_empty() and not FileAccess.file_exists(audio_path) \
		and s.custom_media_entries.size() == 1 and str(s.custom_media_entries[0].id) == str(v.entry.get("id")) \
		and FileAccess.file_exists(store.absolute_path(v.entry)) and _cm_files().size() == 1 \
		and re2 != null and re2.custom_media_entries.size() == 1 and saves[0] == 3
	var unknown: Dictionary = store.remove_entry("no_such_id")
	var unknown_ok: bool = not unknown.ok and unknown.code == CustomMedia.E_NOT_FOUND and saves[0] == 3
	var fresh_saved: bool = ResourceSaver.save(RSSettings.new(), fresh_tres) == OK
	var fresh_clean: bool = fresh_saved and not FileAccess.get_file_as_string(fresh_tres).contains("custom_media")
	re = null
	re2 = null
	DirAccess.remove_absolute(tres)
	DirAccess.remove_absolute(fresh_tres)
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, written and reloaded and plays and removed and unknown_ok and fresh_clean,
		"saved_after_each_change=%s(saves=%d) reloaded_same=%s reloaded_plays=%s remove_cleans_file_and_entry=%s unknown_id_refused=%s defaults_not_written=%s" % [
		written, saves[0], reloaded, plays, removed, unknown_ok, fresh_clean])


# ================== custom media UI and playback (M5 Task 2) ==================
## Restores RS.custom_media / RS.settings after a check that borrowed them.
func _cm_restore_rs(agreed_was: bool, entries_was: Array[Dictionary]) -> void:
	RS.custom_media.root = CustomMedia.DEFAULT_ROOT
	RS.settings.custom_media_copyright_agreed = agreed_was
	RS.settings.custom_media_entries = entries_was
	if is_instance_valid(RS.win_config.ck_custom_media_agree):
		RS.win_config.ck_custom_media_agree.set_pressed_no_signal(agreed_was)
		RS.win_config.set_custom_media_status("", false)
		RS.win_config._refresh_custom_media_gate()
		RS.win_config.refresh_custom_media_list()


## Custom media drawer in the config window, on the shown window before Start.
## RS.custom_media is pointed at a scratch folder in the smoke data dir for the
## check (user://custom_media/ is never created) and restored afterwards.
## - built on the Media & Chat tab below the Discord invite, collapsed by default (drawer button toggle);
## - the copyright agreement is off by default, its checkbox unticked, "Add
##   sound" / "Add video" disabled, the status line shows the gate hint,
##   open_custom_media_picker refuses (no dialog, hook not called) and an import
##   through the drawer is refused by the store too (not_agreed);
## - ticking the checkbox writes RS.settings and enables both buttons; the
##   picker then opens with the audio filter (*.wav, *.ogg, *.mp3) or the video
##   filter (*.ogv) (hook), and the dialog it builds is an open-file dialog on
##   the whole file system (ACCESS_FILESYSTEM);
## - the ffmpeg command is shown verbatim;
## - adding the .ogg and the .ogv fixtures (as a picked file would be) adds two
##   rows with Preview / Remove, copies the files into the media folder, uses the
##   name field (then cleared) and shows a green status; an .mp4 is refused with
##   a red status holding the ffmpeg command and adds no row;
## - removing both deletes the copies and leaves the "nothing added" label;
## - opening / closing the drawer and adding / removing items never changes
##   the window size or natural_height and records no shown resize
##   (shown_resizes +0; config_shown_once covers the whole run too).
func _test_config_custom_media_drawer() -> void:
	_begin()
	const NAME := "config_custom_media_drawer"
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	await _physics_frames(2)
	var shown: bool = wc.visible
	var built: bool = wc.btn_custom_media_drawer != null and wc.vb_custom_media != null and wc.ck_custom_media_agree != null \
		and wc.btn_custom_media_add_audio != null and wc.btn_custom_media_add_video != null \
		and wc.ln_custom_media_ffmpeg != null and wc.lb_custom_media_status != null and wc.vb_custom_media_list != null \
		and wc.btn_custom_media_drawer.is_inside_tree() and wc.vb_custom_media.is_inside_tree()
	if not built or not _cm_reset_dirs():
		_report(NAME, false, "custom media controls missing from the config window (built=%s) or scratch folders not in the smoke data dir" % built)
		return
	var agreed_was: bool = s.custom_media_copyright_agreed
	var entries_was: Array[Dictionary] = s.custom_media_entries.duplicate()
	var real_dir := ProjectSettings.globalize_path(CustomMedia.DEFAULT_ROOT)
	RS.custom_media.root = CM_ROOT
	wc.refresh_custom_media_list()
	var placed: bool = wc.btn_custom_media_drawer.get_parent() == wc.vb_media \
		and wc.btn_custom_media_drawer.get_index() > wc.gc_media_fields.get_index() \
		and wc.tab_index_of(wc.vb_custom_media) == RSWinConfig.TAB_MEDIA
	var collapsed: bool = not wc.is_custom_media_drawer_open() and not wc.vb_custom_media.visible \
		and not wc.btn_custom_media_drawer.button_pressed and wc.btn_custom_media_drawer.toggle_mode
	var size0: Vector2i = wc.size
	var natural0: int = wc.natural_height
	var resizes0: int = _config_resized_shown.size()
	var picks: Array = []
	wc.custom_media_picker_hook = func(kind: String, filters: PackedStringArray) -> void: picks.append([kind, filters])

	# Gate: nothing can be added before the agreement.
	var gated: bool = s.custom_media_copyright_agreed == false and not wc.ck_custom_media_agree.button_pressed \
		and wc.btn_custom_media_add_audio.disabled and wc.btn_custom_media_add_video.disabled \
		and wc.lb_custom_media_status.text == RSWinConfig.CUSTOM_MEDIA_GATE_HINT
	var picker_refused: bool = not wc.open_custom_media_picker(CustomMedia.KIND_AUDIO) \
		and not wc.open_custom_media_picker(CustomMedia.KIND_VIDEO) and picks.is_empty() and wc.fd_custom_media == null \
		and wc.custom_media_status_error and wc.lb_custom_media_status.text == RSWinConfig.CUSTOM_MEDIA_GATE_HINT
	var r_gate: Dictionary = await wc.import_custom_media(_cm_source("tone_660hz.ogg"))
	var import_refused: bool = not r_gate.ok and r_gate.code == CustomMedia.E_NOT_AGREED and wc.custom_media_rows().is_empty() \
		and _cm_files().is_empty() and wc.custom_media_status_error

	# Media & Chat tab (a click on it), open the drawer (a click), tick the
	# agreement (a click).
	wc.select_tab(RSWinConfig.TAB_MEDIA)
	await _physics_frames(2)
	wc.btn_custom_media_drawer.button_pressed = true
	await _physics_frames(3)
	await get_tree().process_frame
	var opened: bool = wc.is_custom_media_drawer_open() and wc.ck_custom_media_agree.is_visible_in_tree() \
		and wc.btn_custom_media_add_audio.is_visible_in_tree()
	var fits_w: bool = wc.content_min_width() <= wc.scroll_viewport_width()
	wc.ck_custom_media_agree.button_pressed = true
	var unlocked: bool = s.custom_media_copyright_agreed and not wc.btn_custom_media_add_audio.disabled \
		and not wc.btn_custom_media_add_video.disabled and wc.lb_custom_media_status.text.is_empty()
	var audio_pick: bool = wc.open_custom_media_picker(CustomMedia.KIND_AUDIO)
	var video_pick: bool = wc.open_custom_media_picker(CustomMedia.KIND_VIDEO)
	var filters_ok: bool = audio_pick and video_pick and picks.size() == 2 \
		and picks[0][0] == CustomMedia.KIND_AUDIO and str(picks[0][1]).contains("*.wav") and str(picks[0][1]).contains("*.ogg") \
		and str(picks[0][1]).contains("*.mp3") and not str(picks[0][1]).contains("*.ogv") \
		and picks[1][0] == CustomMedia.KIND_VIDEO and str(picks[1][1]).contains("*.ogv") and not str(picks[1][1]).contains("*.wav")
	var fd: FileDialog = wc._custom_media_dialog()
	var dialog_ok: bool = fd != null and fd.access == FileDialog.ACCESS_FILESYSTEM and fd.file_mode == FileDialog.FILE_MODE_OPEN_FILE \
		and not fd.visible
	var ffmpeg_ok: bool = wc.ln_custom_media_ffmpeg.text == CM_FFMPEG and not wc.ln_custom_media_ffmpeg.editable

	# Add (as the dialog's file_selected would), then a refused file.
	wc.ln_custom_media_name.text = "Smoke honk"
	await wc._on_custom_media_file_selected(_cm_source("tone_660hz.ogg"))
	var honk_ok: bool = wc.custom_media_rows().size() == 1 and not wc.custom_media_status_error \
		and wc.ln_custom_media_name.text.is_empty() and s.custom_media_entries.size() == 1 \
		and str(s.custom_media_entries[0].name) == "Smoke honk" and _cm_files().size() == 1
	await wc._on_custom_media_file_selected(_cm_source("testsrc_64x48.ogv"))
	var rows_after_add: Array[HBoxContainer] = wc.custom_media_rows()
	var clip_ok: bool = rows_after_add.size() == 2 and s.custom_media_entries.size() == 2 and _cm_files().size() == 2
	var row_controls: bool = clip_ok
	for row: HBoxContainer in rows_after_add:
		row_controls = row_controls and row.get_node_or_null(^"btn_preview") is Button and row.get_node_or_null(^"btn_remove") is Button
	await wc._on_custom_media_file_selected(_cm_source_bytes("clip.mp4", "not really media".to_utf8_buffer()))
	var refused_ok: bool = wc.custom_media_status_error and wc.custom_media_status_text.contains(CM_FFMPEG) \
		and wc.custom_media_rows().size() == 2 and s.custom_media_entries.size() == 2
	await _physics_frames(3)
	await get_tree().process_frame
	var size_full: Vector2i = wc.size

	# Remove both.
	var removed_ok := true
	for e: Dictionary in s.custom_media_entries.duplicate():
		var path: String = RS.custom_media.absolute_path(e)
		var r: Dictionary = wc.remove_custom_media(str(e.id))
		removed_ok = removed_ok and r.ok and not FileAccess.file_exists(path) and not wc.custom_media_status_error
	removed_ok = removed_ok and wc.custom_media_rows().is_empty() and s.custom_media_entries.is_empty() and _cm_files().is_empty() \
		and wc.vb_custom_media_list.get_node_or_null(^"lb_custom_media_empty") != null
	await _physics_frames(2)
	# Close the drawer (a click).
	wc.btn_custom_media_drawer.button_pressed = false
	await _physics_frames(3)
	await get_tree().process_frame
	var closed: bool = not wc.is_custom_media_drawer_open() and not wc.vb_custom_media.visible
	wc.select_tab(RSWinConfig.TAB_START)
	await _physics_frames(2)
	var same_size: bool = size_full == size0 and wc.size == size0 and wc.natural_height == natural0 \
		and _config_resized_shown.size() == resizes0
	var no_real_dir: bool = not DirAccess.dir_exists_absolute(real_dir)

	wc.custom_media_picker_hook = Callable()
	_cm_restore_rs(agreed_was, entries_was)
	RS.save_settings()
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, shown and placed and collapsed and gated and picker_refused and import_refused and opened and fits_w \
			and unlocked and filters_ok and dialog_ok and ffmpeg_ok and honk_ok and clip_ok and row_controls and refused_ok \
			and removed_ok and closed and same_size and no_real_dir,
		"shown=%s media_tab_below_discord=%s collapsed_by_default=%s add_gated_until_agreed=%s picker_refused=%s import_refused=%s opened=%s fits_width=%s agree_unlocks=%s filters=%s dialog_filesystem=%s ffmpeg_hint=%s added_ogg=%s added_ogv=%s rows_preview_remove=%s mp4_refused_with_hint=%s removed=%s closed=%s same_size=%s(%s full %s closed %s natural %d -> %d shown_resizes +%d) real_folder_untouched=%s" % [
		shown, placed, collapsed, gated, picker_refused, import_refused, opened, fits_w, unlocked, filters_ok, dialog_ok, ffmpeg_ok,
		honk_ok, clip_ok, row_controls, refused_ok, removed_ok, closed, same_size, size0, size_full, wc.size, natural0, wc.natural_height,
		_config_resized_shown.size() - resizes0, no_real_dir])


## #77 low: a failed settings save is never reported as ok. On a scratch store
## whose persist returns ERR_FILE_CANT_WRITE: an import fails with code
## save_failed (an error that says the settings could not be saved), the
## registry is as before and the copy is deleted; a remove fails the same way,
## the entry is back and its file is kept. With a good persist both work. Wired
## for real: a store bound to RS.save_settings with saves refused
## (RSLoader.settings_save_block_reason, as a locked settings file) gets
## save_failed too and RS.settings is unchanged; the drawer shows it in red.
func _test_custom_media_persist_failure() -> void:
	_begin()
	const NAME := "custom_media_persist_failure"
	if not _cm_reset_dirs():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var fail := [true]
	var calls := [0]
	var persist := func() -> Error:
		calls[0] += 1
		return ERR_FILE_CANT_WRITE if fail[0] else OK
	var store := CustomMedia.new(s, CM_ROOT, persist)
	var src := _cm_source("tone_440hz.wav")
	var r1: Dictionary = store.import_file(src, "Save fails")
	var import_rolled_back: bool = not r1.ok and r1.code == CustomMedia.E_SAVE_FAILED and str(r1.error).contains("could not be saved") \
		and s.custom_media_entries.is_empty() and _cm_files().is_empty() and calls[0] == 1
	fail[0] = false
	var r2: Dictionary = store.import_file(src, "Saved")
	var import_ok: bool = r2.ok and s.custom_media_entries.size() == 1 and _cm_files().size() == 1
	var path: String = store.absolute_path(r2.entry) if r2.ok else ""
	fail[0] = true
	var r3: Dictionary = store.remove_entry(str(r2.entry.get("id", "")))
	var remove_rolled_back: bool = not r3.ok and r3.code == CustomMedia.E_SAVE_FAILED and s.custom_media_entries.size() == 1 \
		and str(s.custom_media_entries[0].get("id", "")) == str(r2.entry.get("id", "x")) and FileAccess.file_exists(path) \
		and store.load_stream(str(r2.entry.get("id", ""))) != null
	fail[0] = false
	var r4: Dictionary = store.remove_entry(str(r2.entry.get("id", "")))
	var remove_ok: bool = r4.ok and s.custom_media_entries.is_empty() and not FileAccess.file_exists(path)

	# Real wiring: RS.save_settings refusing to write.
	var loader: RSLoader = RS.loader
	var block_was: String = loader.settings_save_block_reason
	var agreed_was: bool = RS.settings.custom_media_copyright_agreed
	var entries_was: Array[Dictionary] = RS.settings.custom_media_entries.duplicate()
	var errs_before: PackedStringArray = _logger.take()
	RS.settings.custom_media_copyright_agreed = true
	RS.custom_media.root = CM_ROOT
	loader.settings_save_block_reason = "smoke custom_media_persist_failure"
	var wc: RSWinConfig = RS.win_config
	var r5: Dictionary = await wc.import_custom_media(_cm_source("tone_660hz.ogg"))
	var rs_rolled_back: bool = not r5.ok and r5.code == CustomMedia.E_SAVE_FAILED and RS.settings.custom_media_entries.is_empty() \
		and _cm_files().is_empty() and wc.custom_media_status_error and wc.custom_media_status_text.contains("could not be saved") \
		and wc.custom_media_rows().is_empty()
	loader.settings_save_block_reason = block_was
	# The refused save's push_error is expected here; drop it so _report doesn't count it.
	_logger.take()
	_cm_restore_rs(agreed_was, entries_was)
	var resaved: bool = RS.save_settings() == OK
	var no_early_errs: bool = errs_before.is_empty()
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, import_rolled_back and import_ok and remove_rolled_back and remove_ok and rs_rolled_back and resaved and no_early_errs,
		"import_save_failed_rolled_back=%s(%s) import_ok_after=%s remove_save_failed_kept=%s(%s) remove_ok_after=%s rs_save_refused_rolled_back+red_status=%s(%s) resaved=%s%s" % [
		import_rolled_back, r1.code, import_ok, remove_rolled_back, r3.code, remove_ok, rs_rolled_back, r5.code, resaved,
		"" if no_early_errs else " | error before the save block: %s" % errs_before[0]])


# ============ custom media data folder, migration and async copy ==============
# Scratch folders in the smoke data dir stand in for the old media folder
# (CM_LEGACY, as user://custom_media/ of an older version) and a custom data
# folder (CM_DATA; its media folder CM_DATA/custom_media). The real
# user://custom_media/ and RS.settings are never touched.
const CM_LEGACY := "user://smoke_cm_legacy"
const CM_DATA := "user://smoke_cm_data"
const CM_NEW := "user://smoke_cm_data/custom_media"


## Empty CM_LEGACY, CM_DATA (no media folder in it yet) and CM_SRC.
func _cm_mig_reset() -> bool:
	DirAccess.remove_absolute(ProjectSettings.globalize_path(CM_DATA.path_join("blocker")))
	DirAccess.remove_absolute(ProjectSettings.globalize_path(CM_DATA.path_join("link_media")))
	for d: String in [CM_NEW, CM_DATA, CM_LEGACY, CM_SRC]:
		_cm_rmdir(d)
	for d: String in [CM_DATA, CM_LEGACY, CM_SRC]:
		DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(d))
	return _in_smoke_dir(ProjectSettings.globalize_path(CM_DATA)) and _in_smoke_dir(ProjectSettings.globalize_path(CM_LEGACY)) \
		and _in_smoke_dir(ProjectSettings.globalize_path(CM_SRC))


func _cm_mig_cleanup() -> void:
	_cm_mig_reset()
	for d: String in [CM_DATA, CM_LEGACY, CM_SRC]:
		DirAccess.remove_absolute(ProjectSettings.globalize_path(d))


func _cm_put(dir: String, file: String, bytes: PackedByteArray) -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
	var f := FileAccess.open(dir.path_join(file), FileAccess.WRITE)
	if f != null:
		f.store_buffer(bytes)
		f.close()


func _cm_get(dir: String, file: String) -> PackedByteArray:
	var path := dir.path_join(file)
	return FileAccess.get_file_as_bytes(path) if FileAccess.file_exists(path) else PackedByteArray()


func _cm_has_parts(dir: String) -> bool:
	var da := DirAccess.open(dir)
	if da == null:
		return false
	for f: String in da.get_files():
		if f.ends_with(".part"):
			return true
	return false


func _cm_fixture(fixture: String) -> PackedByteArray:
	return FileAccess.get_file_as_bytes(CM_FIXTURES + fixture)


## A store as RSMain sets it up with a custom data folder: imports go to
## CM_NEW, the old folder CM_LEGACY is legacy_root.
func _cm_mig_store(s: RSSettings, persist: Callable = Callable()) -> CustomMedia:
	var store := CustomMedia.new(s, CM_NEW, persist)
	store.legacy_root = CM_LEGACY
	return store


## Media folder location rules (RSCustomMedia.root_for_data_dir / use_data_dir):
## no custom data folder (data_dir = the user data dir, with or without a
## trailing "/", or blank) -> user://custom_media/ as before, no legacy folder,
## start_migration / migrate_now do nothing and create nothing; a custom data
## folder -> <data_dir>/custom_media with user://custom_media/ as legacy_root,
## nothing created by use_data_dir, and start_migration with no old media is a
## no-op that clears legacy_root and creates no folder. The running app
## (smoke: no settings.ini data folder) uses the folder for RSSettings.data_dir,
## has no legacy folder and nothing running.
func _test_custom_media_root_follows_data_dir() -> void:
	_begin()
	const NAME := "custom_media_root_follows_data_dir"
	if not _cm_mig_reset():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var user_dir := OS.get_user_data_dir()
	var scratch := ProjectSettings.globalize_path(CM_DATA)
	var real_dir := ProjectSettings.globalize_path(CustomMedia.LEGACY_ROOT)
	var real_existed: bool = DirAccess.dir_exists_absolute(real_dir)
	var rules: bool = CustomMedia.root_for_data_dir(user_dir) == CustomMedia.DEFAULT_ROOT \
		and CustomMedia.root_for_data_dir(user_dir + "/") == CustomMedia.DEFAULT_ROOT \
		and CustomMedia.root_for_data_dir("") == CustomMedia.DEFAULT_ROOT \
		and CustomMedia.root_for_data_dir(scratch) == scratch.path_join("custom_media") \
		and CustomMedia.same_path(CustomMedia.DEFAULT_ROOT, user_dir.path_join("custom_media")) \
		and not CustomMedia.same_path(CM_LEGACY, CM_NEW)
	var rs_store: bool = CustomMedia.same_path(RS.custom_media.root, CustomMedia.root_for_data_dir(RSSettings.data_dir)) \
		and RS.custom_media.legacy_root.is_empty() and not RS.custom_media.is_busy()
	var s := RSSettings.new()
	var unset := CustomMedia.new(s)
	unset.use_data_dir(user_dir)
	var unset_ok: bool = unset.root == CustomMedia.DEFAULT_ROOT and unset.legacy_root.is_empty() \
		and not unset.start_migration() and not unset.is_busy() \
		and str(unset.migrate_now().get("state", "")) == CustomMedia.MIGRATION_NONE
	var custom := CustomMedia.new(s)
	custom.use_data_dir(scratch)
	var custom_root: bool = custom.root == scratch.path_join("custom_media") and custom.legacy_root == CustomMedia.LEGACY_ROOT \
		and not DirAccess.dir_exists_absolute(scratch.path_join("custom_media"))
	# Nothing in the (absent) old folder: no thread, no folder, legacy cleared.
	var no_op: bool = not custom.start_migration() and not custom.is_busy() and custom.legacy_root.is_empty() \
		and not DirAccess.dir_exists_absolute(scratch.path_join("custom_media")) \
		and DirAccess.dir_exists_absolute(real_dir) == real_existed
	_cm_mig_cleanup()
	_report(NAME, rules and rs_store and unset_ok and custom_root and no_op,
		"rules=%s rs_store_follows_data_dir=%s(root=%s legacy='%s') data_dir_unset_same_folder_no_op=%s custom_data_dir_root=%s no_old_media_no_op=%s" % [
		rules, rs_store, RS.custom_media.root, RS.custom_media.legacy_root, unset_ok, custom_root, no_op])


## Normal move: the old folder holds a .wav and a .ogv (both in the registry)
## and an unrelated notes.txt. Before: entries resolve into the old folder and
## play. migrate_now: state done, both files in the new folder with the same
## bytes, gone from the old one, notes.txt untouched (so the old folder stays),
## no .part left, registry and other settings unchanged and not saved (nothing
## renamed), entries resolve into the new folder and still play, legacy_root
## cleared; a new import goes into the new folder.
func _test_custom_media_migration_move() -> void:
	_begin()
	const NAME := "custom_media_migration_move"
	if not _cm_mig_reset():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var wav := _cm_fixture("tone_440hz.wav")
	var ogv := _cm_fixture("testsrc_64x48.ogv")
	_cm_put(CM_LEGACY, "honk.wav", wav)
	_cm_put(CM_LEGACY, "clip.ogv", ogv)
	_cm_put(CM_LEGACY, "notes.txt", "keep me".to_utf8_buffer())
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	s.thanks_min_bits = 41
	var entries: Array[Dictionary] = [
		{"id": "mig_honk", "name": "Mig honk", "kind": "audio", "file": "honk.wav"},
		{"id": "mig_clip", "name": "Mig clip", "kind": "video", "file": "clip.ogv"},
	]
	s.custom_media_entries = entries
	var entries_before := var_to_str(s.custom_media_entries)
	var saves := [0]
	var persist := func() -> Error:
		saves[0] += 1
		return OK
	var store := _cm_mig_store(s, persist)
	var before_ok: bool = store.absolute_path(entries[0]) == CM_LEGACY.path_join("honk.wav") \
		and store.load_stream("mig_honk") is AudioStreamWAV and store.load_stream("mig_clip") is VideoStreamTheora
	var res: Dictionary = store.migrate_now()
	var moved: bool = str(res.get("state", "")) == CustomMedia.MIGRATION_DONE and _cm_get(CM_NEW, "honk.wav") == wav \
		and _cm_get(CM_NEW, "clip.ogv") == ogv and not FileAccess.file_exists(CM_LEGACY.path_join("honk.wav")) \
		and not FileAccess.file_exists(CM_LEGACY.path_join("clip.ogv")) and not _cm_has_parts(CM_NEW)
	var others_kept: bool = _cm_get(CM_LEGACY, "notes.txt") == "keep me".to_utf8_buffer()
	var registry_same: bool = var_to_str(s.custom_media_entries) == entries_before and saves[0] == 0 and s.thanks_min_bits == 41 \
		and s.custom_media_copyright_agreed
	var resolves: bool = store.legacy_root.is_empty() and store.absolute_path(entries[0]) == CM_NEW.path_join("honk.wav") \
		and store.absolute_path(entries[1]) == CM_NEW.path_join("clip.ogv") and store.validate_entry(entries[1]).is_empty() \
		and store.load_stream("mig_honk") is AudioStreamWAV and store.load_stream("mig_clip") is VideoStreamTheora
	var r: Dictionary = store.import_file(_cm_source("tone_660hz.ogg"), "After move")
	var import_new: bool = r.ok and FileAccess.file_exists(CM_NEW.path_join(str(r.entry.get("file", "")))) and saves[0] == 1
	_cm_mig_cleanup()
	_report(NAME, before_ok and moved and others_kept and registry_same and resolves and import_new,
		"played_from_old_before=%s moved_same_bytes=%s other_files_untouched=%s registry_unchanged_not_saved=%s(saves=%d) paths_resolve_after=%s import_into_new=%s result=%s" % [
		before_ok, moved, others_kept, registry_same, saves[0], resolves, import_new, res])


## Name collisions never overwrite and keep both files:
## - a.wav (registry) differs from the new folder's a.wav: the new a.wav keeps
##   its bytes; the old one is copied as a_2.wav and the entry renamed to it.
##   First with a failing save: the entry is rolled back, the old a.wav stays and
##   still plays (resolved from the old folder), the verified a_2.wav copy is
##   kept (a recovered settings.tmp.tres may point at it) but unused, state
##   partial. Then with a working save: that copy is reused (no a_3.wav), entry
##   -> a_2.wav (saved), old a.wav deleted, it plays from the new folder, the
##   other entry unchanged.
## - b.mp3 (not in the registry) differs: kept as b_2.mp3, new b.mp3 untouched.
## - c.ogg with the same bytes in both (an earlier run copied it, then stopped):
##   the old copy is dropped, the new one kept.
## The old folder is removed once it is empty.
func _test_custom_media_migration_collision() -> void:
	_begin()
	const NAME := "custom_media_migration_collision"
	if not _cm_mig_reset():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var wav := _cm_fixture("tone_440hz.wav")
	var mp3 := _cm_fixture("tone_880hz.mp3")
	var ogg := _cm_fixture("tone_660hz.ogg")
	var theirs_a := "someone else's a.wav".to_utf8_buffer()
	var theirs_b := "someone else's b.mp3".to_utf8_buffer()
	_cm_put(CM_LEGACY, "a.wav", wav)
	_cm_put(CM_NEW, "a.wav", theirs_a)
	_cm_put(CM_LEGACY, "b.mp3", mp3)
	_cm_put(CM_NEW, "b.mp3", theirs_b)
	_cm_put(CM_LEGACY, "c.ogg", ogg)
	_cm_put(CM_NEW, "c.ogg", ogg)
	var s := RSSettings.new()
	var entries: Array[Dictionary] = [
		{"id": "col_a", "name": "Col a", "kind": "audio", "file": "a.wav"},
		{"id": "col_c", "name": "Col c", "kind": "audio", "file": "c.ogg"},
	]
	s.custom_media_entries = entries
	var entries_before := var_to_str(s.custom_media_entries)
	var fail := [true]
	var calls := [0]
	var persist := func() -> Error:
		calls[0] += 1
		return ERR_FILE_CANT_WRITE if fail[0] else OK
	var store := _cm_mig_store(s, persist)

	var r1: Dictionary = store.migrate_now()
	var a_entry: Dictionary = store.find_entry("col_a")
	var save_failed_kept: bool = int(r1.get("save_error", OK)) == ERR_FILE_CANT_WRITE \
		and var_to_str(s.custom_media_entries) == entries_before and _cm_get(CM_LEGACY, "a.wav") == wav \
		and _cm_get(CM_NEW, "a.wav") == theirs_a and _cm_get(CM_NEW, "a_2.wav") == wav \
		and (r1.get("renamed", {}) as Dictionary).is_empty() \
		and str(r1.get("state", "")) == CustomMedia.MIGRATION_PARTIAL and store.legacy_root == CM_LEGACY \
		and store.absolute_path(a_entry) == CM_LEGACY.path_join("a.wav") and store.load_stream("col_a") is AudioStreamWAV
	var orphan_kept_both: bool = _cm_get(CM_NEW, "b.mp3") == theirs_b and _cm_get(CM_NEW, "b_2.mp3") == mp3 \
		and not FileAccess.file_exists(CM_LEGACY.path_join("b.mp3"))
	var same_bytes_deduped: bool = _cm_get(CM_NEW, "c.ogg") == ogg and not FileAccess.file_exists(CM_LEGACY.path_join("c.ogg")) \
		and not FileAccess.file_exists(CM_NEW.path_join("c_2.ogg"))

	fail[0] = false
	var r2: Dictionary = store.migrate_now()
	a_entry = store.find_entry("col_a")
	var renamed_ok: bool = str(r2.get("state", "")) == CustomMedia.MIGRATION_DONE and str(a_entry.get("file", "")) == "a_2.wav" \
		and _cm_get(CM_NEW, "a.wav") == theirs_a and _cm_get(CM_NEW, "a_2.wav") == wav \
		and not FileAccess.file_exists(CM_NEW.path_join("a_3.wav")) and not (r2.get("created", []) as Array).has("a_2.wav") \
		and not FileAccess.file_exists(CM_LEGACY.path_join("a.wav")) and str(store.find_entry("col_c").get("file", "")) == "c.ogg" \
		and store.absolute_path(a_entry) == CM_NEW.path_join("a_2.wav") and store.load_stream("col_a") is AudioStreamWAV \
		and calls[0] == 2 and not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(CM_LEGACY)) \
		and not _cm_has_parts(CM_NEW)
	_cm_mig_cleanup()
	_report(NAME, save_failed_kept and orphan_kept_both and same_bytes_deduped and renamed_ok,
		"failed_save_rolled_back_old_kept=%s unreferenced_kept_both=%s same_bytes_deduped=%s renamed_after_good_save=%s(entry=%s saves=%d) results=%s / %s" % [
		save_failed_kept, orphan_kept_both, same_bytes_deduped, renamed_ok, a_entry.get("file", ""), calls[0], r1, r2])


## Interrupted copies leave the originals intact and are retried:
## - x.wav.part (a copy killed mid-way) in the new folder is removed first;
## - a copy that fails part-way (copy_fault_after_bytes, as a full disk would)
##   leaves the original byte-identical in the old folder, no x.wav and no
##   x.wav.part in the new one, the entry still plays from the old folder,
##   state partial, while a smaller file (y.ogg) moves;
## - the next run (fault cleared) moves x.wav: state done, no .part anywhere.
func _test_custom_media_migration_interrupted() -> void:
	_begin()
	const NAME := "custom_media_migration_interrupted"
	if not _cm_mig_reset():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var wav := _cm_fixture("tone_440hz.wav")  # ~22 KB
	var ogg := _cm_fixture("tone_660hz.ogg")  # ~4 KB
	_cm_put(CM_LEGACY, "x.wav", wav)
	_cm_put(CM_NEW, "x.wav.part", wav.slice(0, 1000))
	_cm_put(CM_LEGACY, "y.ogg", ogg)
	var s := RSSettings.new()
	var entries: Array[Dictionary] = [
		{"id": "int_x", "name": "Int x", "kind": "audio", "file": "x.wav"},
		{"id": "int_y", "name": "Int y", "kind": "audio", "file": "y.ogg"},
	]
	s.custom_media_entries = entries
	var store := _cm_mig_store(s)
	store.copy_fault_after_bytes = 10000 # x.wav fails part-way, y.ogg is smaller and gets through
	var r1: Dictionary = store.migrate_now()
	var failed: Dictionary = r1.get("failed", {})
	var stale_part_removed: bool = int(r1.get("parts_removed", 0)) >= 1
	var original_intact: bool = failed.has("x.wav") and _cm_get(CM_LEGACY, "x.wav") == wav \
		and not FileAccess.file_exists(CM_NEW.path_join("x.wav")) and not _cm_has_parts(CM_NEW) and not _cm_has_parts(CM_LEGACY)
	var still_plays: bool = str(r1.get("state", "")) == CustomMedia.MIGRATION_PARTIAL and store.legacy_root == CM_LEGACY \
		and store.absolute_path(entries[0]) == CM_LEGACY.path_join("x.wav") and store.load_stream("int_x") is AudioStreamWAV
	var other_moved: bool = _cm_get(CM_NEW, "y.ogg") == ogg and not FileAccess.file_exists(CM_LEGACY.path_join("y.ogg")) \
		and store.load_stream("int_y") is AudioStreamOggVorbis
	store.copy_fault_after_bytes = -1
	var r2: Dictionary = store.migrate_now()
	var retried: bool = str(r2.get("state", "")) == CustomMedia.MIGRATION_DONE and _cm_get(CM_NEW, "x.wav") == wav \
		and not FileAccess.file_exists(CM_LEGACY.path_join("x.wav")) and not _cm_has_parts(CM_NEW) \
		and store.absolute_path(entries[0]) == CM_NEW.path_join("x.wav") and store.load_stream("int_x") is AudioStreamWAV \
		and str(s.custom_media_entries[0].get("file", "")) == "x.wav"
	_cm_mig_cleanup()
	_report(NAME, stale_part_removed and original_intact and still_plays and other_moved and retried,
		"stale_part_removed=%s failed_copy_original_intact=%s still_plays_from_old=%s other_file_moved=%s retry_moves_it=%s results=%s / %s" % [
		stale_part_removed, original_intact, still_plays, other_moved, retried, r1, r2])


## Already migrated: a second run on the same store and a fresh store as at the
## next start (legacy_root set again, old folder gone) change nothing (same
## files and bytes, no save, no thread). The old file showing up again with
## the same bytes (its delete had failed) is dropped, not copied as z_2.wav.
func _test_custom_media_migration_rerun() -> void:
	_begin()
	const NAME := "custom_media_migration_rerun"
	if not _cm_mig_reset():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var wav := _cm_fixture("tone_440hz.wav")
	_cm_put(CM_LEGACY, "z.wav", wav)
	var s := RSSettings.new()
	var entries: Array[Dictionary] = [{"id": "re_z", "name": "Re z", "kind": "audio", "file": "z.wav"}]
	s.custom_media_entries = entries
	var saves := [0]
	var persist := func() -> Error:
		saves[0] += 1
		return OK
	var store := _cm_mig_store(s, persist)
	var first: bool = str(store.migrate_now().get("state", "")) == CustomMedia.MIGRATION_DONE
	var files_after := var_to_str(DirAccess.get_files_at(CM_NEW))
	var again: Dictionary = store.migrate_now()
	var next_start := _cm_mig_store(s, persist)
	var started: bool = next_start.start_migration()
	var again2: Dictionary = next_start.migrate_now()
	var unchanged: bool = first and str(again.get("state", "")) == CustomMedia.MIGRATION_DONE and not started \
		and not next_start.is_busy() and not again2.has("moved") and var_to_str(DirAccess.get_files_at(CM_NEW)) == files_after \
		and _cm_get(CM_NEW, "z.wav") == wav and saves[0] == 0 and str(s.custom_media_entries[0].get("file", "")) == "z.wav" \
		and next_start.load_stream("re_z") is AudioStreamWAV
	_cm_put(CM_LEGACY, "z.wav", wav)
	var third := _cm_mig_store(s, persist)
	var r3: Dictionary = third.migrate_now()
	var dup_dropped: bool = (r3.get("deduped", []) as Array).has("z.wav") and not FileAccess.file_exists(CM_LEGACY.path_join("z.wav")) \
		and not FileAccess.file_exists(CM_NEW.path_join("z_2.wav")) and var_to_str(DirAccess.get_files_at(CM_NEW)) == files_after \
		and saves[0] == 0
	_cm_mig_cleanup()
	_report(NAME, unchanged and dup_dropped,
		"rerun_no_change=%s(files=%s saves=%d) same_bytes_again_dropped=%s result=%s" % [unchanged, files_after, saves[0], dup_dropped, r3])


## The new folder can't be used: keep the old one, lose nothing.
## - unwritable: the data folder's "custom_media" would sit under a file
##   (CM_DATA/blocker is a file), so it can't be created: state fallback, root
##   becomes the old folder, legacy_root cleared, the file untouched and still
##   playing, nothing saved; an import then goes into the old folder too. A
##   store with no media to move falls back the same way at its first import.
##   All of it without an engine error (the path is checked before any folder
##   is created: RSCustomMedia._make_dir_quiet); the blocking file is untouched.
## - same folder spelled differently (absolute path + "/"): nothing to do,
##   files untouched.
## - same folder through a symlink (where the OS lets us create one; skipped
##   otherwise, e.g. Windows without the privilege): the probe file shows it,
##   state fallback, the file is NOT deleted.
func _test_custom_media_migration_fallback() -> void:
	_begin()
	const NAME := "custom_media_migration_fallback"
	if not _cm_mig_reset():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var wav := _cm_fixture("tone_440hz.wav")
	_cm_put(CM_LEGACY, "u.wav", wav)
	_cm_put(CM_DATA, "blocker", "a file, not a folder".to_utf8_buffer())
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var entries: Array[Dictionary] = [{"id": "fb_u", "name": "Fb u", "kind": "audio", "file": "u.wav"}]
	s.custom_media_entries = entries
	var saves := [0]
	var persist := func() -> Error:
		saves[0] += 1
		return OK
	var blocked_root := CM_DATA.path_join("blocker").path_join("custom_media")
	var store := CustomMedia.new(s, blocked_root, persist)
	store.legacy_root = CM_LEGACY
	var r1: Dictionary = store.migrate_now()
	var unwritable_ok: bool = r1.get("unwritable", false) and str(r1.get("state", "")) == CustomMedia.MIGRATION_FALLBACK \
		and store.root == CM_LEGACY and store.legacy_root.is_empty() and _cm_get(CM_LEGACY, "u.wav") == wav \
		and store.load_stream("fb_u") is AudioStreamWAV and saves[0] == 0
	var r_imp: Dictionary = store.import_file(_cm_source("tone_660hz.ogg"), "Into old")
	var import_old: bool = r_imp.ok and FileAccess.file_exists(CM_LEGACY.path_join(str(r_imp.entry.get("file", ""))))
	# No media to move, unusable new folder: the first import falls back.
	var s2 := RSSettings.new()
	s2.custom_media_copyright_agreed = true
	var lazy := CustomMedia.new(s2, blocked_root)
	lazy.legacy_root = CM_LEGACY
	var r_lazy: Dictionary = lazy.import_file(_cm_source("tone_880hz.mp3"), "Lazy")
	var lazy_ok: bool = r_lazy.ok and lazy.root == CM_LEGACY and FileAccess.file_exists(CM_LEGACY.path_join(str(r_lazy.entry.get("file", ""))))
	# Refused up front, quietly (no engine error: _report counts those): the
	# blocking file is untouched and nothing was created under or beside it; a
	# normal nested folder is still created.
	var blocked_abs := ProjectSettings.globalize_path(blocked_root)
	var nested_abs := ProjectSettings.globalize_path(CM_DATA.path_join("nested/deeper"))
	var quiet_refusal: bool = int(r1.get("error", OK)) != OK \
		and _cm_get(CM_DATA, "blocker") == "a file, not a folder".to_utf8_buffer() \
		and not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(CM_DATA.path_join("blocker"))) \
		and CustomMedia._make_dir_quiet(blocked_abs) != OK and not DirAccess.dir_exists_absolute(blocked_abs) \
		and CustomMedia._make_dir_quiet(nested_abs) == OK and DirAccess.dir_exists_absolute(nested_abs)
	DirAccess.remove_absolute(nested_abs)
	DirAccess.remove_absolute(nested_abs.get_base_dir())
	# Same folder, other spelling.
	var spelled := CustomMedia.new(s, ProjectSettings.globalize_path(CM_LEGACY) + "/", persist)
	spelled.legacy_root = CM_LEGACY
	var files_before := var_to_str(DirAccess.get_files_at(CM_LEGACY))
	var r_same: Dictionary = spelled.migrate_now()
	var same_ok: bool = not r_same.has("moved") and var_to_str(DirAccess.get_files_at(CM_LEGACY)) == files_before \
		and _cm_get(CM_LEGACY, "u.wav") == wav
	# Same folder through a symlink.
	var link := CM_DATA.path_join("link_media")
	var link_note := "skipped"
	var link_ok := true
	var da := DirAccess.open(CM_DATA)
	if da != null and da.create_link(ProjectSettings.globalize_path(CM_LEGACY), ProjectSettings.globalize_path(link)) == OK:
		var linked := CustomMedia.new(s, link, persist)
		linked.legacy_root = CM_LEGACY
		var r_link: Dictionary = linked.migrate_now()
		link_ok = r_link.get("same_folder", false) and str(r_link.get("state", "")) == CustomMedia.MIGRATION_FALLBACK \
			and _cm_get(CM_LEGACY, "u.wav") == wav and var_to_str(DirAccess.get_files_at(CM_LEGACY)) == files_before
		link_note = str(link_ok)
		DirAccess.remove_absolute(ProjectSettings.globalize_path(link)) # the link only, never its target
	var no_saves: bool = saves[0] == 1 # only the "Into old" import saved
	_cm_mig_cleanup()
	_report(NAME, unwritable_ok and import_old and lazy_ok and quiet_refusal and same_ok and link_ok and no_saves,
		"unwritable_keeps_old=%s import_into_old=%s first_import_falls_back=%s quiet_refusal_blocker_untouched=%s same_folder_spelled_no_op=%s symlink_same_folder=%s saves=%d result=%s" % [
		unwritable_ok, import_old, lazy_ok, quiet_refusal, same_ok, link_note, saves[0], r1])


## The background migration as RSMain runs it at launch (start_migration), with
## quit mid-move (shutdown, from RSMain._exit_tree) and the next start. Two
## registered files in the old folder; a.wav sorts first and is copied in small
## slowed chunks:
## - running: start_migration true, busy (job migrate, busy_changed true),
##   a.wav.part appears in the new folder; import_file_async and remove_entry
##   are refused with code busy and change nothing;
## - shutdown mid-copy of a.wav: not busy, state partial, busy_changed false,
##   no migration_finished, both originals byte-identical in the old folder,
##   nothing (no copy, no .part) in the new folder or a .part in the old one,
##   registry unchanged and not saved, entries still play from the old folder;
## - a later start_migration in the same frame (before the cancelled worker's
##   queued finish has run; that finish must not be taken for the new run):
##   the move finishes, migration_finished fires once with the new run's
##   result (done, not cancelled, both moved), both files in the new folder with
##   the same bytes, gone from the old one, no .part, legacy_root cleared,
##   entries play from the new folder, nothing saved.
func _test_custom_media_migration_background() -> void:
	_begin()
	const NAME := "custom_media_migration_background"
	if not _cm_mig_reset():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var wav := _cm_fixture("tone_440hz.wav")  # ~22 KB
	var ogg := _cm_fixture("tone_660hz.ogg")  # ~4 KB
	_cm_put(CM_LEGACY, "a.wav", wav)
	_cm_put(CM_LEGACY, "b.ogg", ogg)
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var entries: Array[Dictionary] = [
		{"id": "bg_a", "name": "Bg a", "kind": "audio", "file": "a.wav"},
		{"id": "bg_b", "name": "Bg b", "kind": "audio", "file": "b.ogg"},
	]
	s.custom_media_entries = entries
	var entries_before := var_to_str(s.custom_media_entries)
	var saves := [0]
	var persist := func() -> Error:
		saves[0] += 1
		return OK
	var store := _cm_mig_store(s, persist)
	var busy_events: Array = []
	store.busy_changed.connect(func(b: bool) -> void: busy_events.append(b))
	var finished: Array = []
	store.migration_finished.connect(func(r: Dictionary) -> void: finished.append(r))
	store.copy_chunk_bytes = 256
	store.copy_chunk_delay_usec = 20000 # ~88 chunks x 20 ms for a.wav: still copying when we quit

	# --- running ---
	var started: bool = store.start_migration()
	var part_seen: bool = await _until(func() -> bool: return FileAccess.file_exists(CM_NEW.path_join("a.wav.part")), 5.0)
	var running: bool = started and part_seen and store.is_busy() and store.busy_job() == CustomMedia.JOB_MIGRATE \
		and store.migration_state == CustomMedia.MIGRATION_RUNNING and busy_events == [true]
	var imp: Dictionary = await store.import_file_async(_cm_source("tone_660hz.ogg", "new_one.ogg"), "New one")
	var rem: Dictionary = store.remove_entry("bg_a")
	var refused: bool = not imp.get("ok", true) and imp.get("code", &"") == CustomMedia.E_BUSY \
		and not rem.get("ok", true) and rem.get("code", &"") == CustomMedia.E_BUSY \
		and var_to_str(s.custom_media_entries) == entries_before and saves[0] == 0 \
		and not FileAccess.file_exists(CM_NEW.path_join("new_one.ogg"))

	# --- quit mid-copy ---
	store.shutdown()
	var originals_kept: bool = _cm_get(CM_LEGACY, "a.wav") == wav and _cm_get(CM_LEGACY, "b.ogg") == ogg
	var nothing_new: bool = not FileAccess.file_exists(CM_NEW.path_join("a.wav")) \
		and not FileAccess.file_exists(CM_NEW.path_join("b.ogg")) and not _cm_has_parts(CM_NEW) and not _cm_has_parts(CM_LEGACY)
	var stopped: bool = not store.is_busy() and store.migration_state == CustomMedia.MIGRATION_PARTIAL \
		and busy_events == [true, false] and finished.is_empty() and store.legacy_root == CM_LEGACY \
		and var_to_str(s.custom_media_entries) == entries_before and saves[0] == 0 \
		and store.absolute_path(entries[0]) == CM_LEGACY.path_join("a.wav") and store.load_stream("bg_a") is AudioStreamWAV

	# --- next start, same frame: the cancelled run's queued finish is still pending ---
	store.copy_chunk_bytes = CustomMedia.COPY_CHUNK_BYTES
	store.copy_chunk_delay_usec = 0
	var restarted: bool = store.start_migration()
	var done: bool = await _until(func() -> bool: return not finished.is_empty() and not store.is_busy(), 10.0)
	await _physics_frames(3) # a stale second finish would show up here
	var r: Dictionary = finished[0] if not finished.is_empty() else {}
	var moved_list: Array = r.get("moved", [])
	var result_ok: bool = done and finished.size() == 1 and str(r.get("state", "")) == CustomMedia.MIGRATION_DONE \
		and not r.get("cancelled", true) and moved_list.has("a.wav") and moved_list.has("b.ogg")
	var moved: bool = _cm_get(CM_NEW, "a.wav") == wav and _cm_get(CM_NEW, "b.ogg") == ogg \
		and not FileAccess.file_exists(CM_LEGACY.path_join("a.wav")) and not FileAccess.file_exists(CM_LEGACY.path_join("b.ogg")) \
		and not _cm_has_parts(CM_NEW) and store.legacy_root.is_empty() and store.migration_state == CustomMedia.MIGRATION_DONE \
		and busy_events == [true, false, true, false] and saves[0] == 0 \
		and var_to_str(s.custom_media_entries) == entries_before \
		and store.absolute_path(entries[0]) == CM_NEW.path_join("a.wav") and store.load_stream("bg_a") is AudioStreamWAV \
		and store.load_stream("bg_b") is AudioStreamOggVorbis
	store.shutdown() # no-op unless a check above failed with a job still running
	_cm_mig_cleanup()
	_report(NAME, running and refused and originals_kept and nothing_new and stopped and restarted and result_ok and moved,
		"running=%s(started=%s part_seen=%s) import_and_remove_refused_busy=%s quit_originals_kept=%s quit_nothing_left_in_new=%s quit_state_partial=%s restarted=%s finished_once_new_result=%s(finishes=%d) moved=%s busy_events=%s result=%s" % [
		running, started, part_seen, refused, originals_kept, nothing_new, stopped, restarted, result_ok, finished.size(), moved, busy_events, r])


## Background copy (import_file_async), the way the config drawer adds a file:
## with small slowed chunks, while the copy runs the store is busy
## (busy_changed true), frames keep coming (the window doesn't freeze), a
## second import is refused with code busy and nothing is listed yet; when it
## finishes the entry is added and saved once, the copy has the same bytes, no
## .part is left and busy_changed false fired. Quitting mid-copy (shutdown):
## the .part existed during the copy, afterwards no .part and no copy are left,
## the registry is unchanged, nothing was saved and the awaiting call gets a
## refusal; the worker's late finish adds nothing.
func _test_custom_media_async_import() -> void:
	_begin()
	const NAME := "custom_media_async_import"
	if not _cm_reset_dirs():
		_report(NAME, false, "scratch folders not in the smoke data dir")
		return
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var saves := [0]
	var persist := func() -> Error:
		saves[0] += 1
		return OK
	var store := CustomMedia.new(s, CM_ROOT, persist)
	var busy_events: Array = []
	store.busy_changed.connect(func(b: bool) -> void: busy_events.append(b))
	store.copy_chunk_bytes = 1024
	store.copy_chunk_delay_usec = 3000
	var ogv := _cm_fixture("testsrc_64x48.ogv")
	var src := _cm_source("testsrc_64x48.ogv")
	var busy_frames := [0]
	var count_frames := func() -> void:
		if store.is_busy():
			busy_frames[0] += 1
	get_tree().process_frame.connect(count_frames)
	var pending: Array = []
	var job := func() -> void:
		var res_a: Dictionary = await store.import_file_async(src, "Async clip")
		pending.append(res_a)
	job.call()
	var during: bool = store.is_busy() and store.busy_job() == CustomMedia.JOB_IMPORT and busy_events == [true] \
		and s.custom_media_entries.is_empty() and pending.is_empty()
	var second: Dictionary = store.import_file(_cm_source("tone_440hz.wav"))
	var second_async: Dictionary = await store.import_file_async(_cm_source("tone_440hz.wav"))
	var refused: bool = not second.ok and second.code == CustomMedia.E_BUSY and not second_async.ok and second_async.code == CustomMedia.E_BUSY
	var done: bool = await _until(func(): return not pending.is_empty(), 5.0)
	var r: Dictionary = pending[0] if done else {}
	var finished: bool = done and r.get("ok", false) and not store.is_busy() and busy_events == [true, false] \
		and s.custom_media_entries.size() == 1 and _cm_get(CM_ROOT, str(r.entry.get("file", ""))) == ogv \
		and not _cm_has_parts(CM_ROOT) and saves[0] == 1 and store.load_stream(str(r.entry.get("id", ""))) is VideoStreamTheora
	var not_frozen: bool = busy_frames[0] >= 1

	# Quit while a copy is in flight.
	store.copy_chunk_bytes = 512
	store.copy_chunk_delay_usec = 20000 # ~44 chunks x 20 ms: still copying when we quit
	var entries_before := var_to_str(s.custom_media_entries)
	var files_before := var_to_str(_cm_files())
	var pending2: Array = []
	var job2 := func() -> void:
		var r2: Dictionary = await store.import_file_async(_cm_source("tone_440hz.wav", "quit_me.wav"), "Quit me")
		pending2.append(r2)
	job2.call()
	await _physics_frames(3)
	var part_seen: bool = store.is_busy() and FileAccess.file_exists(CM_ROOT.path_join("quit_me.wav.part"))
	store.shutdown()
	var cleaned: bool = not store.is_busy() and not FileAccess.file_exists(CM_ROOT.path_join("quit_me.wav.part")) \
		and not FileAccess.file_exists(CM_ROOT.path_join("quit_me.wav")) and var_to_str(s.custom_media_entries) == entries_before \
		and saves[0] == 1 and busy_events.back() == false \
		and pending2.size() == 1 and not pending2[0].ok and pending2[0].code == CustomMedia.E_COPY_FAILED
	await _physics_frames(3)
	var stays_clean: bool = var_to_str(_cm_files()) == files_before and var_to_str(s.custom_media_entries) == entries_before \
		and pending2.size() == 1 and saves[0] == 1
	get_tree().process_frame.disconnect(count_frames)
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, during and refused and finished and not_frozen and part_seen and cleaned and stays_clean,
		"busy_while_copying=%s second_import_refused_busy=%s finished_added_saved_once=%s(%s) frames_while_busy=%d part_during_copy=%s quit_mid_copy_cleaned=%s no_late_add=%s busy_events=%s" % [
		during, refused, finished, r.get("error", ""), busy_frames[0], part_seen, cleaned, stays_clean, busy_events])


## Runtime playback through RS.custom_media_player (overlay started), with a
## scratch store (player.store) in the smoke data dir:
## - audio: play() adds one AudioStreamPlayer on the Effects bus (scaled by the
##   "Effects volume" slider), playing, freed when it finishes;
## - video: play() shows the CanvasLayer (layer 100) with a full-viewport
##   AspectRatioContainer (fit, centered) holding an expanding
##   VideoStreamPlayer on the Effects bus, playing; when the clip finishes the
##   layer is hidden, the stream dropped and video_ended says "finished";
## - a channel-point reward titled exactly like an entry plays it (EventSub,
##   RSCustom.on_channel_points_redeemed falls through to play_reward); a
##   built-in title still runs its own effect only;
## - fallback without errors: an unknown id, an entry whose copy is missing, a
##   video whose copy was replaced by junk (corrupt) and an empty file are
##   refused (false, last_error says why), nothing is added or shown, and the
##   check raises no error.
func _test_custom_media_playback() -> void:
	_begin()
	const NAME := "custom_media_playback"
	var p = RS.custom_media_player
	if p == null or not _cm_reset_dirs():
		_report(NAME, false, "RS.custom_media_player missing (%s) or scratch folders not in the smoke data dir" % (p == null))
		return
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var store := CustomMedia.new(s, CM_ROOT)
	var a: Dictionary = store.import_file(_cm_source("tone_440hz.wav"), "Smoke custom reward")
	var v: Dictionary = store.import_file(_cm_source("testsrc_64x48.ogv"), "Smoke clip")
	if not (a.ok and v.ok):
		_report(NAME, false, "fixture import failed: %s %s" % [a.error, v.error])
		return
	p.stop_all()
	p.store = store
	var ended: Array = []
	var on_ended := func(id: String, reason: String) -> void: ended.append([id, reason])
	p.video_ended.connect(on_ended)

	# Audio on the Effects bus, freed when finished.
	var n0: int = p.audio_players.size()
	var started_a: bool = p.play(str(a.entry.id))
	var ap: AudioStreamPlayer = p.audio_players.back() if not p.audio_players.is_empty() else null
	var audio_ok: bool = started_a and p.audio_players.size() == n0 + 1 and ap != null and ap.bus == RSSfx.BUS \
		and AudioServer.get_bus_index(RSSfx.BUS) != -1 and (ap.playing or ap.has_stream_playback())
	# Capture the player's instance id, not the node: the player is freed on
	# finish, and a lambda whose captured Object was freed raises an error on
	# every call ("Lambda capture ... was freed").
	var ap_id: int = ap.get_instance_id() if ap != null else 0
	var audio_freed: bool = await _until(func(): return p.audio_players.size() == n0 and not is_instance_id_valid(ap_id), 4.0)

	# Video on the overlay layer, scaled to the viewport, hidden when finished.
	var started_v: bool = p.play(str(v.entry.id))
	var vplays: bool = await _until(func(): return p.video_player.is_playing(), 2.0)
	var vp_size: Vector2 = p.video_box.get_viewport_rect().size
	var video_ok: bool = started_v and vplays and p.is_video_showing() and p.video_layer.layer == CustomMediaPlayerScript.VIDEO_LAYER \
		and p.video_player.bus == RSSfx.BUS and p.video_player.expand \
		and p.video_box.stretch_mode == AspectRatioContainer.STRETCH_FIT \
		and is_equal_approx(p.video_box.anchor_right, 1.0) and is_equal_approx(p.video_box.anchor_bottom, 1.0) \
		and p.video_box.size.is_equal_approx(vp_size) \
		and p.video_box.mouse_filter == Control.MOUSE_FILTER_IGNORE and p.video_player.mouse_filter == Control.MOUSE_FILTER_IGNORE
	var video_done: bool = await _until(func(): return not p.is_video_showing(), 6.0)
	video_done = video_done and not p.video_layer.visible and p.video_player.stream == null \
		and ended.size() >= 1 and ended.back()[0] == str(v.entry.id) and ended.back()[1] == "finished"

	# Channel-point reward named like an entry.
	var n1: int = p.audio_players.size()
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body("Smoke custom reward"))
	var reward_ok: bool = await _until(func(): return p.audio_players.size() > n1, 2.0)
	p.stop_audio()
	# Media named like the built-in "Hydration Check" reward still plays, with the water.
	for me: Dictionary in s.custom_media_entries:
		if str(me.get("id", "")) == str(a.entry.id):
			me["name"] = RSHydration.REWARD_TITLE
	RS.hydration.seconds_scale = 0.1
	_eventsub("channel.channel_points_custom_reward_redemption.add", _reward_body(RSHydration.REWARD_TITLE))
	var hydration_ok: bool = await _until(func(): return p.audio_players.size() > 0 and RS.hydration.is_showing(), 2.0)
	hydration_ok = await _until(func(): return not RS.hydration.queue.is_busy(), 3.0) and hydration_ok
	RS.hydration.seconds_scale = 1.0
	p.stop_audio()
	var not_named: bool = not p.play_reward("No entry has this title") and p.audio_players.is_empty() and not p.is_video_showing()

	# Fallback: unknown id, missing copy, corrupt video, empty file.
	var refused0: int = p.plays_refused
	var unknown_ok: bool = not p.play("no_such_id") and p.last_error.contains("no media")
	DirAccess.remove_absolute(ProjectSettings.globalize_path(store.absolute_path(a.entry)))
	var missing_ok: bool = not p.play(str(a.entry.id)) and p.last_error.contains("missing") and p.audio_players.is_empty()
	var vf := FileAccess.open(store.absolute_path(v.entry), FileAccess.WRITE)
	if vf != null:
		vf.store_buffer("junk, not a Theora video".to_utf8_buffer())
		vf.close()
	var corrupt_ok: bool = not p.play(str(v.entry.id)) and not p.is_video_showing() and not p.video_layer.visible
	var hollow := FileAccess.open(store.absolute_path(v.entry), FileAccess.WRITE)
	if hollow != null:
		hollow.close()
	var empty_ok: bool = not p.play_by_name("Smoke clip") and p.last_error.contains("empty") and not p.is_video_showing()
	var counted: bool = p.plays_refused == refused0 + 4

	p.video_ended.disconnect(on_ended)
	p.stop_all()
	p.store = null
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, audio_ok and audio_freed and video_ok and video_done and reward_ok and hydration_ok and not_named \
			and unknown_ok and missing_ok and corrupt_ok and empty_ok and counted,
		"audio_effects_bus=%s audio_freed_on_finish=%s video_overlay_fit=%s(viewport %s box %s) video_hidden_on_finish=%s(%s) reward_title_plays=%s hydration_title_plays_both=%s unknown_title_silent=%s refused_unknown=%s refused_missing=%s refused_corrupt=%s refused_empty=%s refusals_counted=%s last_error='%s'" % [
		audio_ok, audio_freed, video_ok, vp_size, p.video_box.size, video_done, ended, reward_ok, hydration_ok, not_named,
		unknown_ok, missing_ok, corrupt_ok, empty_ok, counted, p.last_error])


## #78 low: the custom media picker's file_selected after the config window was
## closed (here: hidden after Start, as when it is closed while the native
## picker is still open) imports nothing and saves nothing: no entry, no copy
## in the (scratch) media folder, no settings save, status unchanged,
## custom_media_picks_ignored + 1. The agreement is on and RS.custom_media
## points at a scratch folder, so a broken guard would show up as an import.
## The visible-window import is config_custom_media_drawer.
func _test_custom_media_pick_hidden() -> void:
	_begin()
	const NAME := "custom_media_pick_ignored_hidden"
	var wc: RSWinConfig = RS.win_config
	if wc.visible or not _cm_reset_dirs():
		_report(NAME, false, "config window visible (%s) or scratch folders not in the smoke data dir" % wc.visible)
		return
	var s: RSSettings = RS.settings
	var agreed_was: bool = s.custom_media_copyright_agreed
	var entries_was: Array[Dictionary] = s.custom_media_entries.duplicate()
	s.custom_media_copyright_agreed = true
	RS.custom_media.root = CM_ROOT
	var src := _cm_source("tone_660hz.ogg")
	var saves0: int = RS.loader.settings_saves_ok
	var refused0: int = RS.loader.settings_saves_refused
	var dirty0: bool = RS._settings_dirty
	var status0: String = wc.custom_media_status_text
	var rows0: int = wc.custom_media_rows().size()
	var ignored0: int = wc.custom_media_picks_ignored
	var entries0: int = s.custom_media_entries.size()
	wc._on_custom_media_file_selected(src)
	await get_tree().process_frame
	var ignored: bool = wc.custom_media_picks_ignored == ignored0 + 1
	var nothing_imported: bool = s.custom_media_entries.size() == entries0 and _cm_files().is_empty() \
		and wc.custom_media_rows().size() == rows0
	var nothing_saved: bool = RS.loader.settings_saves_ok == saves0 and RS.loader.settings_saves_refused == refused0 \
		and RS._settings_dirty == dirty0
	var status_same: bool = wc.custom_media_status_text == status0
	var still_hidden: bool = not wc.visible
	_cm_restore_rs(agreed_was, entries_was)
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, ignored and nothing_imported and nothing_saved and status_same and still_hidden,
		"ignored=%s nothing_imported=%s nothing_saved=%s(saves %d -> %d) status_unchanged=%s window_still_hidden=%s" % [
		ignored, nothing_imported, nothing_saved, saves0, RS.loader.settings_saves_ok, status_same, still_hidden])


## #78 low: a .ogv that starts playing but never shows a decoded frame (good
## header, damaged body) is dropped as failed outside headless. On
## RS.custom_media_player with a scratch store and a shortened poll
## (video_frame_poll_frames = 5, so the 1 s clip can't finish first):
## - policy: requires_video_frame is false for "headless" only, true for
##   Windows / X11 / Wayland / macOS; the live player follows its display
##   server (headless in smoke: off); is_video_frame needs a sized texture;
## - require_video_frame on + no frame (video_texture_probe returns null):
##   video_ended "failed", videos_failed + 1, last_error "showed no picture",
##   layer hidden, stream dropped;
## - require_video_frame on + a 64x48 frame: plays on, box ratio 4:3, no failure;
## - require_video_frame off (headless) + no frame: plays on, no failure.
func _test_custom_media_no_frame() -> void:
	_begin()
	const NAME := "custom_media_no_frame_fallback"
	var p = RS.custom_media_player
	if p == null or not _cm_reset_dirs():
		_report(NAME, false, "RS.custom_media_player missing (%s) or scratch folders not in the smoke data dir" % (p == null))
		return
	var s := RSSettings.new()
	s.custom_media_copyright_agreed = true
	var store := CustomMedia.new(s, CM_ROOT)
	var v: Dictionary = store.import_file(_cm_source("testsrc_64x48.ogv"), "Smoke no frame")
	if not v.ok:
		_report(NAME, false, "fixture import failed: %s" % v.error)
		return
	var policy: bool = not CustomMediaPlayerScript.requires_video_frame("headless") \
		and CustomMediaPlayerScript.requires_video_frame("Windows") and CustomMediaPlayerScript.requires_video_frame("X11") \
		and CustomMediaPlayerScript.requires_video_frame("Wayland") and CustomMediaPlayerScript.requires_video_frame("macOS") \
		and p.require_video_frame == CustomMediaPlayerScript.requires_video_frame(DisplayServer.get_name())
	var frame_tex := ImageTexture.create_from_image(Image.create_empty(64, 48, false, Image.FORMAT_RGB8))
	var frame_check: bool = not CustomMediaPlayerScript.is_video_frame(null) and not CustomMediaPlayerScript.is_video_frame(ImageTexture.new()) \
		and CustomMediaPlayerScript.is_video_frame(frame_tex)
	var require_was: bool = p.require_video_frame
	p.stop_all()
	p.store = store
	p.video_frame_poll_frames = 5
	var ended: Array = []
	var on_ended := func(id: String, reason: String) -> void: ended.append([id, reason])
	p.video_ended.connect(on_ended)
	var id := str(v.entry.id)

	# No frame, frame required: dropped as failed.
	p.require_video_frame = true
	p.video_texture_probe = func() -> Texture2D: return null
	var failed0: int = p.videos_failed
	var started_a: bool = p.play(id)
	var dropped: bool = await _until(func(): return not ended.is_empty(), 3.0)
	var no_frame_ok: bool = started_a and dropped and ended[0] == [id, "failed"] and p.videos_failed == failed0 + 1 \
		and p.last_error.contains("showed no picture") and not p.is_video_showing() and not p.video_layer.visible \
		and p.video_player.stream == null

	# A frame, frame required: plays on with the frame's aspect ratio.
	ended.clear()
	p.video_texture_probe = func() -> Texture2D: return frame_tex
	var started_b: bool = p.play(id)
	var fitted: bool = await _until(func(): return is_equal_approx(p.video_box.ratio, 64.0 / 48.0), 2.0)
	await _physics_frames(8)
	var frame_ok: bool = started_b and fitted and p.videos_failed == failed0 + 1 \
		and not ended.any(func(e): return e[1] == "failed")
	p.stop_video()

	# No frame, frame not required (headless policy): plays on.
	ended.clear()
	p.require_video_frame = false
	p.video_texture_probe = func() -> Texture2D: return null
	var started_c: bool = p.play(id)
	await _physics_frames(10)
	var headless_ok: bool = started_c and p.videos_failed == failed0 + 1 and not ended.any(func(e): return e[1] == "failed")
	p.stop_video()

	p.video_ended.disconnect(on_ended)
	p.video_texture_probe = Callable()
	p.video_frame_poll_frames = CustomMediaPlayerScript.VIDEO_FRAME_POLL_FRAMES
	p.require_video_frame = require_was
	p.stop_all()
	p.store = null
	_cm_rmdir(CM_ROOT)
	_cm_rmdir(CM_SRC)
	_report(NAME, policy and frame_check and no_frame_ok and frame_ok and headless_ok,
		"policy_headless_only=%s(live=%s on %s) frame_check=%s no_frame_dropped=%s(%s last_error='%s') frame_plays_4_3=%s headless_no_frame_plays=%s" % [
		policy, p.require_video_frame, DisplayServer.get_name(), frame_check, no_frame_ok, ended, p.last_error, frame_ok, headless_ok])


## #76 low: the sign-in reset marker can't be written after a good
## save_settings() (its folder is missing): sync_sign_in_reset_marker() returns
## false, keeps sign_in_reset_pending, sets sign_in_reset_marker_failed and
## counts the failure; RS.save_settings() still returns OK but stays dirty (no
## timer restarted) and the connect button tooltip says it is retried. The next
## save, with the marker writable again, writes it, clears the failure and the
## dirty flag, and the reset is still pending. A cancelled reset removes it.
## Real state restored afterwards.
func _test_sign_in_reset_marker_retry() -> void:
	_begin()
	const NAME := "sign_in_reset_marker_retry"
	var tw: RSTwitcher = RS.twitcher
	var path_was: String = tw.sign_in_reset_marker_path
	var pending_was: bool = tw.sign_in_reset_pending
	var cancelled_was: bool = tw._sign_in_reset_cancelled
	var bad_path := "user://smoke_no_such_dir/twitch_sign_in_reset.pending"
	var good_path := "user://smoke_sign_in_reset.pending"
	_remove_test_file(good_path)
	var real_marker_before: bool = FileAccess.file_exists(RSTwitcher.SIGN_IN_RESET_MARKER)
	tw.sign_in_reset_marker_path = bad_path
	tw.sign_in_reset_pending = true
	tw._sign_in_reset_cancelled = false
	var failures0: int = tw.sign_in_reset_marker_failures
	var first: bool = tw.sync_sign_in_reset_marker()
	var kept: bool = not first and tw.sign_in_reset_pending and tw.sign_in_reset_marker_failed \
		and tw.sign_in_reset_marker_failures == failures0 + 1 and not FileAccess.file_exists(bad_path)
	var save1: Error = RS.save_settings()
	var dirty: bool = save1 == OK and RS._settings_dirty and RS._tmr_settings_save.is_stopped() \
		and tw.sign_in_reset_pending and tw.sign_in_reset_marker_failed and tw.sign_in_reset_marker_failures == failures0 + 2
	RS.win_config.refresh_twitch_button()
	var tip: bool = RS.win_config.btn_connect_twitch.tooltip_text.contains("retried at the next save")
	tw.sign_in_reset_marker_path = good_path
	var save2: Error = RS.save_settings()
	var retried: bool = save2 == OK and FileAccess.file_exists(good_path) and tw.sign_in_reset_pending \
		and not tw.sign_in_reset_marker_failed and not RS._settings_dirty
	RS.win_config.refresh_twitch_button()
	var tip_cleared: bool = not RS.win_config.btn_connect_twitch.tooltip_text.contains("retried at the next save")
	tw.sign_in_reset_pending = false
	tw._sign_in_reset_cancelled = true
	var cancel_removed: bool = tw.sync_sign_in_reset_marker() and not FileAccess.file_exists(good_path) \
		and not tw._sign_in_reset_cancelled
	# Restore.
	_remove_test_file(good_path)
	tw.sign_in_reset_marker_path = path_was
	tw.sign_in_reset_pending = pending_was
	tw._sign_in_reset_cancelled = cancelled_was
	tw.sign_in_reset_marker_failed = false
	RS.win_config.refresh_twitch_button()
	var real_untouched: bool = FileAccess.file_exists(RSTwitcher.SIGN_IN_RESET_MARKER) == real_marker_before \
		and tw.sign_in_reset_marker_path == RSTwitcher.SIGN_IN_RESET_MARKER
	_report(NAME, kept and dirty and tip and retried and tip_cleared and cancel_removed and real_untouched,
		"failed_write_keeps_pending=%s save_ok_stays_dirty=%s tooltip_says_retry=%s next_save_writes_marker=%s tooltip_cleared=%s cancel_removes=%s real_marker_untouched=%s" % [
		kept, dirty, tip, retried, tip_cleared, cancel_removed, real_untouched])


## True if `path` is inside RSO_SMOKE_DATA_DIR (case-insensitive on Windows).
func _in_smoke_dir(path: String) -> bool:
	var root := OS.get_environment("RSO_SMOKE_DATA_DIR").replace("\\", "/").trim_suffix("/")
	var p := path.replace("\\", "/")
	if root.is_empty():
		return false
	if OS.get_name() == "Windows":
		return p.to_lower().begins_with(root.to_lower())
	return p.begins_with(root)


## preview() shows "viewer123 unleashed Beans!" + "Thank you!" on its own
## click-through layer and hides after the duration; names are sanitised and
## cut (RSSlots.slots_clean_text, 24 chars); "Anonymous" / "A viewer" texts;
## both presets sit inside the viewport and clear of the event-alert band and
## the slots corner (1920x1080 and 1280x720), and the live banner is placed at
## region() of the current viewport.
func _test_thanks_banner() -> void:
	var idle_before: bool = await _thanks_idle()
	_begin()
	var t: RSThanks = RS.thanks
	var saved := _thanks_save()
	RS.settings.thanks_enabled = true
	RS.settings.thanks_position = RSThanks.PRESET_BOTTOM_CENTER
	t.seconds_override = 0.8

	var t0 := Time.get_ticks_msec()
	t.preview()
	var showing: bool = await _until(func(): return t.is_showing(), 1.0)
	var preview_text := t.current_text()
	var layers := _thanks_layers()
	var text_ok: bool = showing and preview_text == "viewer123 unleashed Beans!" and layers.size() == 1
	var line_ok := false
	var click_through := false
	var placed := false
	var burst_ok := false
	if layers.size() == 1:
		var root := layers[0].get_node_or_null("thanks_root") as Control
		# The sparkle burst: one shot, behind both text lines (first child).
		var burst := layers[0].find_child("thanks_burst", true, false) as CPUParticles2D
		burst_ok = burst != null and burst.one_shot and burst.get_index() == 0 and burst.amount == RSThanks.BURST_AMOUNT \
			and burst.lifetime < RSThanks.DURATION_MIN_S
		var lb_line := layers[0].find_child("lb_thanks_line", true, false) as Label
		line_ok = lb_line != null and lb_line.text == RSThanks.THANKS_LINE
		click_through = root != null and root.mouse_filter == Control.MOUSE_FILTER_IGNORE and not root.is_in_group("UI") \
			and (layers[0] as CanvasLayer).layer == RSThanks.THANKS_LAYER
		placed = root != null and root.position.is_equal_approx(t.current_region().position)
	var hidden: bool = await _until(func(): return not t.is_showing() and _thanks_layers().is_empty(), 2.0)
	var held_s := (Time.get_ticks_msec() - t0) / 1000.0
	var hide_ok: bool = hidden and held_s >= 0.7 and t.current_text() == ""

	# Sanitising + truncation, through the queue: bidi / zero-width / control
	# characters dropped, trimmed, cut to 23 chars + an ellipsis.
	var odd := String.chr(0x202e) + "  Evil" + String.chr(0x200b) + "Name" + "x".repeat(40) + String.chr(0x07) + " "
	var odd_want := "EvilName" + "x".repeat(15) + String.chr(0x2026) + " cheered!"
	t.seconds_override = 0.3
	t.credit(RSThanks.KIND_CHEER, odd, "", 100)
	await _until(func(): return t.is_showing(), 1.0)
	var odd_got := t.current_text()
	var sanitised: bool = odd_got == odd_want
	var texts_ok: bool = RSThanks.banner_text(RSThanks.KIND_CHEER, RSThanks.ANONYMOUS, "") == "Anonymous cheered!" \
		and RSThanks.banner_text(RSThanks.KIND_EXTENSION, "", "Jumpscare") == "A viewer unleashed Jumpscare!" \
		and RSThanks.banner_text(RSThanks.KIND_EXTENSION, "SomeName", "Jumpscare") == "A viewer unleashed Jumpscare!" \
		and RSThanks.banner_text(RSThanks.KIND_POWER_UP, " " + String.chr(0x200b) + " ", "Beans") == "A viewer unleashed Beans!"

	# Regions: inside the viewport, clear of the alert band and the slots glow.
	var regions_ok := true
	var region_desc: PackedStringArray = []
	for vp: Vector2 in [Vector2(1920, 1080), Vector2(1280, 720)]:
		var alerts := Rect2(0.0, RSEventAlerts.EVENT_ALERT_TOP, vp.x,
			RSEventAlerts.EVENT_ALERT_MAX_SLOTS * RSEventAlerts.EVENT_ALERT_SPACING)
		var glow: Rect2 = RSSlots.slots_layout(vp)["glow"]
		for p: String in RSThanks.PRESETS:
			var r := RSThanks.region(p, vp)
			var ok_r: bool = Rect2(Vector2.ZERO, vp).encloses(r) and not r.intersects(alerts) and not r.intersects(glow)
			regions_ok = regions_ok and ok_r
			if vp.x == 1920.0:
				region_desc.append("%s=(%d,%d %dx%d)" % [p, int(r.position.x), int(r.position.y), int(r.size.x), int(r.size.y)])
	var idle_after: bool = await _thanks_idle()
	_thanks_restore(saved)
	_report("thanks_banner", idle_before and text_ok and line_ok and click_through and placed and burst_ok and hide_ok \
		and sanitised and texts_ok and regions_ok and idle_after,
		"preview='%s' thanks_line=%s click_through=%s placed=%s burst=%s hidden_after=%.1fs(%s) sanitised='%s'(%s) anon/no_name_texts=%s regions_clear=%s %s idle=%s" % [
		preview_text, line_ok, click_through, placed, burst_ok, held_s, hide_ok, odd_got, sanitised, texts_ok, regions_ok,
		" ".join(region_desc), idle_after])


## A burst of 3 credits shows in order, one banner at a time. A burst of
## QUEUE_CAP + 2 = 10: one shows, 8 wait, the 10th is dropped (dropped + 1,
## named in queue.last_dropped_desc); the 9 accepted all show; then idle.
func _test_thanks_queue() -> void:
	var idle_before: bool = await _thanks_idle()
	_begin()
	var t: RSThanks = RS.thanks
	var saved := _thanks_save()
	RS.settings.thanks_enabled = true
	t.seconds_override = 0.25
	var seen: Array[String] = []
	var grab := func(text: String) -> void: seen.append(text)
	t.banner_shown.connect(grab)

	var shown0 := t.shown
	var acc3 := 0
	for who: String in ["first", "second", "third"]:
		if t.credit(RSThanks.KIND_POWER_UP, who, "Probe"):
			acc3 += 1
	var max_live := 0
	var deadline := Time.get_ticks_msec() + 6000
	while (t.queue.is_busy() or not _thanks_layers().is_empty()) and Time.get_ticks_msec() < deadline:
		max_live = maxi(max_live, _thanks_layers().size())
		await get_tree().process_frame
	var want3: Array[String] = ["first unleashed Probe!", "second unleashed Probe!", "third unleashed Probe!"]
	var order_ok: bool = acc3 == 3 and seen == want3 and max_live == 1 and t.shown - shown0 == 3

	seen.clear()
	t.seconds_override = 0.1
	var burst := RSThanks.QUEUE_CAP + 2
	var dropped0 := t.dropped
	var shown1 := t.shown
	var accepted := 0
	for i in burst:
		if t.credit(RSThanks.KIND_POWER_UP, "v%d" % (i + 1), "Probe"):
			accepted += 1
	var waiting_full: bool = t.queue.waiting_count() == RSThanks.QUEUE_CAP
	var drop_ok: bool = accepted == burst - 1 and t.dropped - dropped0 == 1 \
		and t.queue.last_dropped_desc.contains("v%d unleashed" % burst)
	var idle_after: bool = await _thanks_idle(burst * 1.0 + 3.0)
	var all_shown: bool = t.shown - shown1 == burst - 1 and seen.size() == burst - 1 \
		and seen[0] == "v1 unleashed Probe!" and seen[seen.size() - 1] == "v%d unleashed Probe!" % (burst - 1)
	t.banner_shown.disconnect(grab)
	_thanks_restore(saved)
	_report("thanks_queue", idle_before and order_ok and waiting_full and drop_ok and all_shown and idle_after,
		"burst3_in_order=%s max_on_screen=%d burst%d accepted=%d waiting_at_cap=%s dropped=%d all_shown=%s idle=%s" % [
		order_ok, max_live, burst, accepted, waiting_full, t.dropped - dropped0, all_shown, idle_after])


## Through real relay frames (kevin extras on): a mapped power-up with an id is
## credited once with its registry label, the same id again is not; an
## extension SKU reads "A viewer"; a cheer id twice -> one banner; an anonymous
## cheer reads "Anonymous"; gate closed -> the power-up isn't credited; banner
## off -> the effect still runs but no banner; thanks_min_bits filters a small
## cheer and lets a bigger one through. A named cheer reads "<name> cheered!".
## The real paid jumpscares (power-up "jumpscare", SKU "jumpscare_woman") show
## their friendly label, never the raw key, and the queued one is credited only
## when its scare starts. No banner shows a Bits amount.
func _test_thanks_paid_hooks() -> void:
	var idle_before: bool = await _thanks_idle()
	await _settle()
	_begin()
	var t: RSThanks = RS.thanks
	var c: RSCustom = RS.custom
	var saved := _thanks_save()
	RS.settings.thanks_enabled = true
	RS.settings.thanks_min_bits = 0
	RS.settings.kevin_channel_extras = true
	t.seconds_override = 0.1
	const PROBE := "smoke_thanks_probe"
	const LABEL := "Smoke Probe"
	var runs := {"power_up": 0, "extension": 0}
	# Added like the real paid entries (_add_paid): credited when the run starts.
	c._add_paid(c.power_up_effects, RSThanks.KIND_POWER_UP, PROBE, LABEL, func(_u, _d): runs["power_up"] += 1)
	c._add_paid(c.extension_effects, RSThanks.KIND_EXTENSION, PROBE, LABEL, func(_u, _d): runs["extension"] += 1)
	var seen: Array[String] = []
	var grab := func(text: String) -> void: seen.append(text)
	t.banner_shown.connect(grab)
	# In smoke the relay is not the cheer source: bind on_cheered to it for this
	# check only (as in paid_dedupe_cheer).
	var relay: RSNivekRelay = RS.nivek_relay
	var was_bound: bool = relay.cheered.is_connected(c.on_cheered)
	if not was_bound:
		relay.cheered.connect(c.on_cheered)
	var pu := {"power_up_id": "smoke", "power_up_title": PROBE, "bits": 1, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	var ext := {"product_sku": PROBE, "bits": 1, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	# Anonymous cheers; the one named cheer (below) turns the name text off.
	var anon := {"user_login": "", "user_name": "", "is_anonymous": true, "bits": 100, "message": "smoke"}
	var steps: PackedStringArray = []

	var n0 := t.credited
	_relay_frame("power_up", pu, "", "smoke-thanks-pu-1")
	_relay_frame("power_up", pu, "", "smoke-thanks-pu-1")
	var pu_once: bool = t.credited - n0 == 1 and runs["power_up"] == 1
	steps.append("power_up_id_twice=%s" % pu_once)

	n0 = t.credited
	_relay_frame("extension", ext, "", "smoke-thanks-ext-1")
	var ext_ok: bool = t.credited - n0 == 1 and runs["extension"] == 1
	steps.append("extension=%s" % ext_ok)

	n0 = t.credited
	_relay_frame("cheer", anon, "", "smoke-thanks-cheer-1")
	_relay_frame("cheer", anon, "", "smoke-thanks-cheer-1")
	var cheer_once: bool = t.credited - n0 == 1
	steps.append("cheer_id_twice=%s" % cheer_once)

	n0 = t.credited
	_relay_frame("cheer", anon)
	var anon_ok: bool = t.credited - n0 == 1
	steps.append("anonymous=%s" % anon_ok)

	n0 = t.credited
	RS.settings.kevin_channel_extras = false
	_relay_frame("power_up", pu, "", "smoke-thanks-pu-gated")
	var gated_ok: bool = t.credited - n0 == 0 and runs["power_up"] == 1
	RS.settings.kevin_channel_extras = true
	steps.append("gate_off_not_credited=%s" % gated_ok)

	n0 = t.credited
	var sup0 := t.suppressed
	RS.settings.thanks_enabled = false
	_relay_frame("power_up", pu, "", "smoke-thanks-pu-off")
	var off_ok: bool = t.credited - n0 == 0 and t.suppressed - sup0 == 1 and runs["power_up"] == 2
	RS.settings.thanks_enabled = true
	steps.append("disabled_effect_only=%s" % off_ok)

	n0 = t.credited
	RS.settings.thanks_min_bits = 500
	_relay_frame("cheer", anon) # 100 bits: below the minimum
	var small_filtered: bool = t.credited - n0 == 0
	var big := anon.duplicate()
	big["bits"] = 600
	_relay_frame("cheer", big)
	var big_ok: bool = t.credited - n0 == 1
	steps.append("min_bits_filters=%s/%s" % [small_filtered, big_ok])
	RS.settings.thanks_min_bits = 0

	# A named cheer through on_cheered. Its name text (destructibles_names) is
	# skipped with the existing names_on_screen_enabled switch: that label
	# renderer has no texture headless. The banner is credited before it.
	var names_was: bool = RS.settings.names_on_screen_enabled
	RS.settings.names_on_screen_enabled = false
	n0 = t.credited
	var named := {"user_login": SMOKE_USER, "user_name": "RsoSmokeUser", "is_anonymous": false, "bits": 100, "message": "smoke"}
	_relay_frame("cheer", named, "", "smoke-thanks-cheer-named")
	var named_ok: bool = t.credited - n0 == 1
	RS.settings.names_on_screen_enabled = names_was

	# The REAL paid jumpscares (power-up "jumpscare", SKU "jumpscare_woman"),
	# shortened with jumpscare_seconds_override. Credited when each scare starts:
	# the power-up at once, the SKU (queued behind it) only when its turn comes.
	var q: RSEffects.Queue = c.jumpscare_queue
	var js_idle: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 5.0)
	c.jumpscare_seconds_override = 0.2
	n0 = t.credited
	var js_pu := {"power_up_id": "smoke", "power_up_title": "jumpscare", "bits": 1, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	var js_sku := {"product_sku": "jumpscare_woman", "bits": 1, "user_login": SMOKE_USER, "user_name": "RsoSmokeUser"}
	_relay_frame("power_up", js_pu, "", "smoke-thanks-js-pu")
	_relay_frame("extension", js_sku, "", "smoke-thanks-js-sku")
	# (Normally at once; _until only covers the queue's gap after an earlier scare.)
	var js_n0: int = n0
	await _until(func(): return t.credited - js_n0 >= 1, 3.0)
	var real_pu_ok: bool = t.credited - n0 == 1 and q.waiting_count() == 1
	var js_drained: bool = await _until(func(): return not q.is_busy() and not _jumpscare_visible(), 5.0)
	var real_sku_ok: bool = js_idle and js_drained and t.credited - n0 == 2
	c.jumpscare_seconds_override = 0.0

	var idle_after: bool = await _thanks_idle()
	var want: Array[String] = ["RsoSmokeUser unleashed Smoke Probe!", "A viewer unleashed Smoke Probe!",
		"Anonymous cheered!", "Anonymous cheered!", "Anonymous cheered!", "RsoSmokeUser cheered!",
		"RsoSmokeUser unleashed a jumpscare!", "A viewer unleashed a jumpscare!"]
	var texts_ok: bool = seen == want
	var raw_key_absent := true
	for s: String in seen:
		if s.contains("jumpscare_woman") or s.contains("unleashed jumpscare!"):
			raw_key_absent = false
	var no_bits := true
	for s: String in seen:
		if s.contains("100") or s.contains("600") or s.to_lower().contains("bits"):
			no_bits = false
	t.banner_shown.disconnect(grab)
	if not was_bound:
		relay.cheered.disconnect(c.on_cheered)
	c.power_up_effects._entries.erase(PROBE)
	c.extension_effects._entries.erase(PROBE)
	_thanks_restore(saved)
	_report("thanks_paid_hooks", idle_before and pu_once and ext_ok and cheer_once and anon_ok and gated_ok and off_ok \
		and small_filtered and big_ok and texts_ok and no_bits and idle_after \
		and named_ok and real_pu_ok and real_sku_ok and raw_key_absent,
		"%s texts=%s no_bits_shown=%s idle=%s named_cheer=%s real_power_up_credited_at_start=%s real_sku_credited_when_run=%s raw_key_absent=%s" % [
		" ".join(steps), seen, no_bits, idle_after, named_ok, real_pu_ok, real_sku_ok, raw_key_absent])


## Slots spins (RSSlots.on_slots_spun): one "<name> spun the slots!" per spin that
## starts on screen, never the result; a repeated spin_id adds none; with
## thanks_slots_enabled off the spin still runs without a banner; with the slots
## widget off nothing runs and nothing is credited; a viewer without any name
## reads "A viewer".
func _test_thanks_slots() -> void:
	var idle_before: bool = await _thanks_idle() and await _slots_idle()
	_begin()
	var t: RSThanks = RS.thanks
	var c: RSCustom = RS.custom
	var saved := _thanks_save()
	var widget_was: bool = RS.settings.slots_widget_enabled
	RS.settings.thanks_enabled = true
	RS.settings.thanks_slots_enabled = true
	RS.settings.slots_widget_enabled = true
	t.seconds_override = 0.1
	t.free_repeat_s = 0.0
	c.slots_seconds_scale = SLOTS_TEST_SCALE
	var seen: Array[String] = []
	var grab := func(text: String) -> void: seen.append(text)
	t.banner_shown.connect(grab)

	var n0 := t.credited
	var win := _slots_body("win", ["seven", "seven", "seven"])
	c.on_slots_spun(win)
	c.on_slots_spun(win)
	var once: bool = t.credited - n0 == 1
	var idle1: bool = await _slots_idle() and await _thanks_idle()

	n0 = t.credited
	var nameless := _slots_body("win", ["seven", "seven", "seven"])
	nameless["user_name"] = ""
	nameless["user_login"] = ""
	c.on_slots_spun(nameless)
	var nameless_ok: bool = t.credited - n0 == 1
	var idle2: bool = await _slots_idle() and await _thanks_idle()

	n0 = t.credited
	var sup0 := t.suppressed
	var runs0: int = RS.slots.slots_runs
	RS.settings.thanks_slots_enabled = false
	c.on_slots_spun(_slots_body("win", ["seven", "seven", "seven"]))
	var off_ok: bool = t.credited == n0 and t.suppressed - sup0 == 1 and RS.slots.slots_runs - runs0 == 1
	RS.settings.thanks_slots_enabled = true
	var idle3: bool = await _slots_idle()

	runs0 = RS.slots.slots_runs
	RS.settings.slots_widget_enabled = false
	c.on_slots_spun(_slots_body("win", ["seven", "seven", "seven"]))
	var hidden_ok: bool = t.credited == n0 and RS.slots.slots_runs == runs0

	var idle_after: bool = await _thanks_idle()
	var want: Array[String] = ["RsoSmokeUser spun the slots!", "A viewer spun the slots!"]
	var texts_ok: bool = seen == want
	t.banner_shown.disconnect(grab)
	c.slots_seconds_scale = 1.0
	RS.settings.slots_widget_enabled = widget_was
	_thanks_restore(saved)
	_report("thanks_slots", idle_before and once and idle1 and nameless_ok and idle2 and off_ok and idle3 and hidden_ok \
		and texts_ok and idle_after,
		"spin_id_twice_once=%s nameless=%s toggle_off_spin_only=%s widget_off=%s texts=%s idle=%s/%s/%s/%s/%s" % [
		once, nameless_ok, off_ok, hidden_ok, seen, idle_before, idle1, idle2, idle3, idle_after])


## Channel-point redemptions (RSCustom.on_channel_points_redeemed): a reward that
## ran is credited once with its title, the same relay id again is not; an
## unmapped title, a closed gate and thanks_redemptions_enabled off give no
## banner (the effect still runs in the last case); a vetted reward is credited
## only when accepted (auto-accept / auto-decline from the in-memory vetting
## list, nothing saved). Also the text rules: no doubled "!", empty title.
func _test_thanks_redemptions() -> void:
	var idle_before: bool = await _thanks_idle()
	_begin()
	var t: RSThanks = RS.thanks
	var c: RSCustom = RS.custom
	var saved := _thanks_save()
	const TYPE := "channel.channel_points_custom_reward_redemption.add"
	const PROBE := "Smoke thanks reward"
	const GATED := "Smoke thanks gated"
	const YES := "Smoke thanks accepted"
	const NO := "Smoke thanks declined"
	RS.settings.thanks_enabled = true
	RS.settings.thanks_redemptions_enabled = true
	RS.settings.kevin_channel_extras = false
	t.seconds_override = 0.1
	t.free_repeat_s = 0.0
	var runs := {PROBE: 0, GATED: 0, YES: 0, NO: 0}
	c.reward_effects.add(PROBE, func(_u, _d): runs[PROBE] += 1)
	c.reward_effects.add(GATED, func(_u, _d): runs[GATED] += 1, false, RSEffects.GATE_KEVIN)
	c.reward_effects.add(YES, c._credit_redemption_first(func(_d): runs[YES] += 1), true)
	c.reward_effects.add(NO, c._credit_redemption_first(func(_d): runs[NO] += 1), true)
	var vetting_was: Dictionary = RS.vetting.user_vetting_list
	RS.vetting.user_vetting_list = {SMOKE_USER: {"warnings": 0,
		"rewards": {YES: RSVetting.Responses.ACCEPT_ALL, NO: RSVetting.Responses.DECLINE_ALL}}}
	var seen: Array[String] = []
	var grab := func(text: String) -> void: seen.append(text)
	t.banner_shown.connect(grab)
	var redeem := func(title: String, id: String = "") -> void:
		var d := RSTwitchEventData.create_from_event_body(TYPE, _reward_body(title))
		d.relay_event_id = id
		c.on_channel_points_redeemed(d)

	var n0 := t.credited
	redeem.call(PROBE, "smoke-thanks-redeem-1")
	redeem.call(PROBE, "smoke-thanks-redeem-1")
	await _physics_frames(5)
	var once: bool = t.credited - n0 == 1 and runs[PROBE] == 1

	n0 = t.credited
	redeem.call("Smoke thanks unmapped")
	redeem.call(GATED)
	redeem.call(NO)
	await _physics_frames(5)
	var none_ok: bool = t.credited == n0 and runs[GATED] == 0 and runs[NO] == 0

	redeem.call(YES)
	await _physics_frames(5)
	var vetted_ok: bool = t.credited - n0 == 1 and runs[YES] == 1

	n0 = t.credited
	var sup0 := t.suppressed
	RS.settings.thanks_redemptions_enabled = false
	redeem.call(PROBE)
	await _physics_frames(5)
	var off_ok: bool = t.credited == n0 and t.suppressed - sup0 == 1 and runs[PROBE] == 2

	var idle_after: bool = await _thanks_idle()
	var want: Array[String] = ["RsoSmokeUser redeemed Smoke thanks reward!", "RsoSmokeUser redeemed Smoke thanks accepted!"]
	var kind := RSThanks.KIND_REDEMPTION
	var texts_ok: bool = seen == want \
		and RSThanks.banner_text(kind, "Ann", "Granades!") == "Ann redeemed Granades!" \
		and RSThanks.banner_text(kind, "Ann", "Ready?") == "Ann redeemed Ready?" \
		and RSThanks.banner_text(kind, "", " ") == "A viewer redeemed a reward!"
	t.banner_shown.disconnect(grab)
	for title: String in runs:
		c.reward_effects._entries.erase(title)
	RS.vetting.user_vetting_list = vetting_was
	_thanks_restore(saved)
	_report("thanks_redemptions", idle_before and once and none_ok and vetted_ok and off_ok and texts_ok and idle_after,
		"id_twice_once=%s unmapped/gated/declined_none=%s accepted_credited=%s toggle_off_effect_only=%s texts=%s(%s) idle=%s/%s" % [
		once, none_ok, vetted_ok, off_ok, texts_ok, seen, idle_before, idle_after])


## Spam guard of the free kinds: the same viewer + trigger inside free_repeat_s is
## skipped (another viewer or reward is not); once FREE_WAITING_MAX banners wait,
## free credits are skipped (throttled, not a queue drop) while paid ones still
## queue; paid credits are never throttled as repeats.
func _test_thanks_free_throttle() -> void:
	var idle_before: bool = await _thanks_idle()
	# Past the gap after the last banner, so the first credit shows at once.
	await _until(func(): return RS.thanks.queue.gap_left_s() <= 0.0, 2.0)
	_begin()
	var t: RSThanks = RS.thanks
	var saved := _thanks_save()
	RS.settings.thanks_enabled = true
	RS.settings.thanks_slots_enabled = true
	RS.settings.thanks_redemptions_enabled = true
	t.seconds_override = 0.1
	t._free_last_ms.clear()
	var thr0 := t.throttled
	var drop0 := t.dropped
	var first: bool = t.credit(RSThanks.KIND_SLOTS, "ann")
	var repeat: bool = t.credit(RSThanks.KIND_SLOTS, "Ann")
	var other_viewer: bool = t.credit(RSThanks.KIND_SLOTS, "bob")
	var other_kind: bool = t.credit(RSThanks.KIND_REDEMPTION, "ann", "Beans")
	var repeat_ok: bool = first and not repeat and other_viewer and other_kind and t.throttled - thr0 == 1
	var full: bool = t.queue.waiting_count() == RSThanks.FREE_WAITING_MAX
	var free_full: bool = t.credit(RSThanks.KIND_REDEMPTION, "cat", "Beans")
	var paid1: bool = t.credit(RSThanks.KIND_POWER_UP, "dan", "Beans")
	var paid2: bool = t.credit(RSThanks.KIND_POWER_UP, "dan", "Beans")
	var room_ok: bool = full and not free_full and paid1 and paid2 and t.throttled - thr0 == 2 and t.dropped == drop0
	var idle_after: bool = await _thanks_idle()
	# The skipped viewer started no window: credited as soon as there is room.
	var later: bool = t.credit(RSThanks.KIND_REDEMPTION, "cat", "Beans")
	idle_after = await _thanks_idle() and idle_after
	_thanks_restore(saved)
	_report("thanks_free_throttle", idle_before and repeat_ok and room_ok and later and idle_after,
		"repeat_skipped=%s paid_keeps_room=%s credited_later=%s idle=%s/%s" % [repeat_ok, room_ok, later, idle_before, idle_after])


## Each config-panel control sets its RSSettings field and marks settings dirty
## (debounced save pending, no direct save: RS.save_settings() would clear the
## dirty flag), and the settings file lives in the smoke data dir. The position
## preset moves a banner that is showing to the new region. The Preview button
## shows a banner.
func _test_thanks_settings() -> void:
	var idle_before: bool = await _thanks_idle()
	_begin()
	var t: RSThanks = RS.thanks
	var wc: RSWinConfig = RS.win_config
	var saved := _thanks_save()
	var in_smoke_dir: bool = _in_smoke_dir(RSSettings.get_settings_filepath())
	var controls: bool = wc.ck_thanks != null and wc.opt_thanks_position != null and wc.sp_thanks_duration != null \
		and wc.sp_thanks_min_bits != null and wc.btn_thanks_preview != null
	var marks: PackedStringArray = []
	# Dirty and the debounce timer running right after the call = marked, not saved.
	var pending := func() -> bool: return RS._settings_dirty and not RS._tmr_settings_save.is_stopped()

	RS._settings_dirty = false
	wc._on_ck_thanks_toggled(false)
	var toggle_ok: bool = RS.settings.thanks_enabled == false and pending.call()
	wc._on_ck_thanks_toggled(true)
	toggle_ok = toggle_ok and RS.settings.thanks_enabled == true
	# The Slots / Rewards sub-toggles, through the real controls; on by default.
	var fresh := RSSettings.new()
	toggle_ok = toggle_ok and fresh.thanks_slots_enabled and fresh.thanks_redemptions_enabled
	var subs := {&"thanks_slots_enabled": wc.ck_thanks_slots, &"thanks_redemptions_enabled": wc.ck_thanks_redemptions}
	for key: StringName in subs:
		var ck: CheckButton = subs[key]
		var was: bool = ck.button_pressed
		for on: bool in [not was, was]:
			RS._settings_dirty = false
			ck.button_pressed = on
			toggle_ok = toggle_ok and RS.settings.get(key) == on and pending.call()
	marks.append("toggle=%s" % toggle_ok)

	RS._settings_dirty = false
	wc._on_sp_thanks_duration_changed(5.0)
	var dur_ok: bool = is_equal_approx(RS.settings.thanks_duration_s, 5.0) and pending.call()
	wc._on_sp_thanks_duration_changed(20.0)
	dur_ok = dur_ok and is_equal_approx(RS.settings.thanks_duration_s, RSThanks.DURATION_MAX_S)
	marks.append("duration=%s" % dur_ok)

	RS._settings_dirty = false
	wc._on_sp_thanks_min_bits_changed(250.0)
	var bits_ok: bool = RS.settings.thanks_min_bits == 250 and pending.call()
	marks.append("min_bits=%s" % bits_ok)

	# Position: a banner showing at bottom_center moves when lower_right is picked.
	t.seconds_override = 1.5
	RS._settings_dirty = false
	wc._on_opt_thanks_position_selected(0)
	var pos_ok: bool = RS.settings.thanks_position == RSThanks.PRESET_BOTTOM_CENTER and pending.call()
	var shown0 := t.shown
	wc._on_btn_thanks_preview_pressed()
	var preview_ok: bool = await _until(func(): return t.is_showing() and t.shown == shown0 + 1, 1.0)
	var vp := get_viewport().get_visible_rect().size
	var layers := _thanks_layers()
	var root: Control = layers[0].get_node_or_null("thanks_root") as Control if preview_ok and layers.size() == 1 else null
	var pos_a: Vector2 = root.position if root != null else Vector2(-1, -1)
	RS._settings_dirty = false
	wc._on_opt_thanks_position_selected(1)
	pos_ok = pos_ok and RS.settings.thanks_position == RSThanks.PRESET_LOWER_RIGHT and pending.call()
	var pos_b: Vector2 = root.position if root != null and is_instance_valid(root) else Vector2(-1, -1)
	var moved: bool = root != null and pos_a.is_equal_approx(RSThanks.region(RSThanks.PRESET_BOTTOM_CENTER, vp).position) \
		and pos_b.is_equal_approx(RSThanks.region(RSThanks.PRESET_LOWER_RIGHT, vp).position) and not pos_a.is_equal_approx(pos_b)
	marks.append("position=%s moved=%s preview=%s" % [pos_ok, moved, preview_ok])

	# Layout: no row's minimum width pushes the panel past the window (it would
	# grow and shift left, clipping every row), and the height measured after
	# layout fits the content. Minimum sizes only, so it holds headless and hidden.
	var pnl := wc.get_node(^"pnl_config") as Control
	var pnl_min_w: float = pnl.get_combined_minimum_size().x
	# Wider content (display/font scaling) scrolls sideways instead of clipping,
	# and at the normal size it fits, so no horizontal scrollbar shows.
	var h_auto: bool = wc.scr_config.horizontal_scroll_mode == ScrollContainer.SCROLL_MODE_AUTO \
		and wc.scr_config.vertical_scroll_mode == ScrollContainer.SCROLL_MODE_AUTO
	var content_min_w: float = wc.content_min_width()
	var view_w: float = wc.scroll_viewport_width()
	var fits_w: bool = view_w > 0.0 and content_min_w <= view_w
	var hbar_visible: bool = wc.scr_config.get_h_scroll_bar().visible
	var width_ok: bool = pnl_min_w <= wc.size.x and pnl.position.x >= 0.0 and h_auto and fits_w \
		and not hbar_visible
	var content_h: int = wc.content_height()
	var height_ok: bool = wc.natural_height > 0 and wc.natural_height >= content_h
	marks.append("width=%s(min %d win %d x %.1f) height=%s(natural %d content %d) h_scroll_auto=%s content_min_w=%.1f scroll_view_w=%.1f fits=%s hbar_visible=%s" % [
		width_ok, int(pnl_min_w), wc.size.x, pnl.position.x, height_ok, wc.natural_height, content_h,
		h_auto, content_min_w, view_w, fits_w, hbar_visible])

	t.hide_now()
	var idle_after: bool = await _thanks_idle()
	_thanks_restore(saved)
	_report("thanks_settings", idle_before and controls and toggle_ok and dur_ok and bits_ok and pos_ok and moved \
		and preview_ok and width_ok and height_ok and in_smoke_dir and idle_after,
		"controls=%s %s settings_in_smoke_dir=%s idle=%s" % [controls, " ".join(marks), in_smoke_dir, idle_after])


# ============================ group goal bar ==================================
## nivek's goal payload (RSNivekRelay.goal_parse shape).
func _goal_body(id: int, title: String, current: int, target: int, status: String = "active", key: String = "") -> Dictionary:
	return {"id": id, "title": title, "current": current, "target": target, "status": status, "effect_key": key}


## nivek's post-ready state frame: kind "goal", seq 0 (not in the replay log),
## envelope id "goal_state:<id>:<current>". _relay_frame can't send seq 0.
func _goal_state_frame(data: Dictionary) -> void:
	var ev := {"seq": 0, "kind": "goal", "id": "goal_state:%d:%d" % [int(data["id"]), int(data["current"])], "data": data}
	RS.nivek_relay._on_message(JSON.stringify({"type": "event", "event": ev}).to_utf8_buffer())


func _goal_layers() -> Array[Node]:
	var out: Array[Node] = []
	for n in get_tree().get_nodes_in_group(RSGoalBar.GOAL_GROUP):
		if not n.is_queued_for_deletion():
			out.append(n)
	return out


## Every Control of the bar ignores the mouse and nothing is in the "UI" group.
func _goal_click_through() -> bool:
	for layer in _goal_layers():
		if layer.is_in_group("UI"):
			return false
		for c in layer.find_children("*", "Control", true, false):
			var ctl := c as Control
			if ctl.mouse_filter != Control.MOUSE_FILTER_IGNORE or ctl.is_in_group("UI"):
				return false
	return true


## Relay connection state the goal checks change (the cursor itself only moves
## forward through sequenced frames, as in the other relay checks).
func _goal_relay_save() -> Dictionary:
	var relay: RSNivekRelay = RS.nivek_relay
	return {"conn": relay._conn_seq, "ready": relay._ready_seen, "ts": relay._newest_ts,
		"subs": relay._enabled_subscription_types.duplicate(),
		"subs_known": relay._enabled_subscription_types_known}


func _goal_relay_restore(saved: Dictionary) -> void:
	var relay: RSNivekRelay = RS.nivek_relay
	relay._conn_seq = saved["conn"]
	relay._ready_seen = saved["ready"]
	relay._newest_ts = saved["ts"]
	relay._enabled_subscription_types = (saved["subs"] as Dictionary).duplicate()
	relay._enabled_subscription_types_known = saved["subs_known"]


## No goal frame before this check -> the bar was never built. Then, live:
## active 250/1000 (title, "250 / 1000", ratio 0.25), 600 updates, 400 for the
## same goal is ignored (counter), the same envelope id again on a new seq is
## applied (not deduped like a paid event), goal 902 replaces it, the bar is
## click-through, and "cancelled" hides it at once.
func _test_goal_bar_frames() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var relay: RSNivekRelay = RS.nivek_relay
	var saved_enabled: bool = RS.settings.goal_bar_enabled
	var saved_relay := _goal_relay_save()
	var never_shown: bool = g.shown == 0 and not g.is_showing() and _goal_layers().is_empty()
	RS.settings.goal_bar_enabled = true
	g.apply_settings()
	var empty_hidden: bool = not g.is_showing()
	relay._ready_seen = true
	var u0 := g.updates
	var i0 := g.ignored
	var s0 := g.shown

	_relay_frame("goal", _goal_body(901, "Smoke goal", 250, 1000), "", "goal:901:250")
	var first: bool = g.is_showing() and g.current_title() == "Smoke goal" and g.current_value() == 250 \
		and g.current_target() == 1000 and is_equal_approx(g.progress_ratio(), 0.25) \
		and g.value_text() == "250 / 1000" and g.shown == s0 + 1
	_relay_frame("goal", _goal_body(901, "Smoke goal", 600, 1000), "", "goal:901:600")
	var second: bool = g.current_value() == 600 and g.value_text() == "600 / 1000" \
		and g.updates == u0 + 2 and g.shown == s0 + 1
	_relay_frame("goal", _goal_body(901, "Smoke goal", 400, 1000), "", "goal:901:400")
	var lower_ignored: bool = g.ignored == i0 + 1 and g.current_value() == 600
	_relay_frame("goal", _goal_body(901, "Smoke goal", 600, 1000), "", "goal:901:600")
	var not_deduped: bool = g.updates == u0 + 3
	_relay_frame("goal", _goal_body(902, "Second goal", 10, 50), "", "goal:902:10")
	var replaced: bool = g.is_showing() and g.current_goal_id() == 902 and g.current_title() == "Second goal" \
		and is_equal_approx(g.progress_ratio(), 0.2) and g.value_text() == "10 / 50"
	await _physics_frames(2)
	var click_through: bool = _goal_layers().size() == 1 and _goal_click_through()
	_relay_frame("goal", _goal_body(902, "Second goal", 20, 50, "cancelled"), "", "goal:902:20")
	var cancelled: bool = not g.is_showing()
	await _physics_frames(2)
	var no_layers: bool = _goal_layers().is_empty()

	g.hide_now()
	RS.settings.goal_bar_enabled = saved_enabled
	_goal_relay_restore(saved_relay)
	_report("goal_bar_frames", never_shown and empty_hidden and first and second and lower_ignored and not_deduped \
		and replaced and click_through and cancelled and no_layers,
		"never_shown=%s empty_hidden=%s first=%s update=%s lower_ignored=%s envelope_not_deduped=%s replaced=%s click_through=%s cancelled_hides=%s no_layers=%s updates=%d ignored=%d" % [
		never_shown, empty_hidden, first, second, lower_ignored, not_deduped, replaced, click_through, cancelled,
		no_layers, g.updates - u0, g.ignored - i0])


## Live unlock: goal 903 active 90/100, then the unlocked frame and a fresh
## goal_unlocked with an unknown effect_key -> one unlock moment (signal with
## the key), full bar reading UNLOCKED!; a duplicate goal_unlocked plays
## nothing; the bar hides after the shortened hold (0.2 s), and a later seq-0
## state frame for the finished goal does not bring it back.
func _test_goal_bar_unlock() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var relay: RSNivekRelay = RS.nivek_relay
	var saved_enabled: bool = RS.settings.goal_bar_enabled
	var saved_relay := _goal_relay_save()
	RS.settings.goal_bar_enabled = true
	g.hold_override = 0.2
	relay._ready_seen = true
	var keys := []
	var on_moment := func(k: String) -> void: keys.append(k)
	g.unlock_moment.connect(on_moment)
	var m0 := g.unlock_moments
	var done := _goal_body(903, "Unlock goal", 100, 100, "unlocked", "smoke_unknown_effect")

	_relay_frame("goal", _goal_body(903, "Unlock goal", 90, 100), _slots_time(), "goal:903:90")
	_relay_frame("goal", done, _slots_time(), "goal:903:100")
	_relay_frame("goal_unlocked", done, _slots_time(), "goal_unlocked:903")
	var once: bool = g.unlock_moments == m0 + 1 and keys.size() == 1 and keys[0] == "smoke_unknown_effect"
	var complete: bool = g.is_showing() and g.is_unlocked() and is_equal_approx(g.progress_ratio(), 1.0) \
		and g.value_text() == RSGoalBar.UNLOCKED_TEXT
	_relay_frame("goal_unlocked", done, _slots_time(), "goal_unlocked:903")
	var no_repeat: bool = g.unlock_moments == m0 + 1 and keys.size() == 1
	var hidden: bool = await _until(func(): return not g.is_showing(), g.hold_s() + RSGoalBar.FADE_OUT_S + 2.0)
	_goal_state_frame(done)
	var stays_hidden: bool = not g.is_showing()

	g.unlock_moment.disconnect(on_moment)
	g.hold_override = 0.0
	g.hide_now()
	RS.settings.goal_bar_enabled = saved_enabled
	_goal_relay_restore(saved_relay)
	_report("goal_bar_unlock", once and complete and no_repeat and hidden and stays_hidden,
		"moment_once=%s (keys %s) complete=%s duplicate_ignored=%s hidden_after_hold=%s finished_stays_hidden=%s" % [
		once, keys, complete, no_repeat, hidden, stays_hidden])


## Reconnect (simulated with _reset_connection_state): goal 904 at 10 and 50,
## goal 905 unlocked and its goal_unlocked replayed before ready -> nothing is
## drawn until ready, the cursor advances through them as usual, and at ready
## only the newest state (905, complete) applies with no unlock moment; 905 was
## never seen by this run, so it is stored and finished but not drawn
## (replay_unlocked_skipped). Then
## nivek's seq-0 state frames (goal 906, below the cursor by definition): each
## one applies, also twice in a row with the same envelope id, while the cursor,
## the cursor file, _conn_seq, events_skipped and cursor_resets stay unchanged.
## Malformed payloads (no target, target 0, current as a string) are dropped
## with a warning (goal_frames_invalid) and change nothing on the bar.
func _test_goal_bar_replay_seq0() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var relay: RSNivekRelay = RS.nivek_relay
	var saved_enabled: bool = RS.settings.goal_bar_enabled
	var saved_relay := _goal_relay_save()
	RS.settings.goal_bar_enabled = true
	g.hold_override = 0.5
	var u0 := g.updates
	var m0 := g.unlock_moments
	var rs0 := g.replay_unlocked_skipped
	var inv0 := relay.goal_frames_invalid

	relay._reset_connection_state()
	var done := _goal_body(905, "Replay done", 100, 100, "unlocked", "smoke_replay_effect")
	_relay_frame("goal", _goal_body(904, "Replay goal", 10, 100), _slots_time(-30), "goal:904:10")
	_relay_frame("goal", _goal_body(904, "Replay goal", 50, 100), _slots_time(-20), "goal:904:50")
	_relay_frame("goal", done, _slots_time(), "goal:905:100")
	var last_seq := _relay_frame("goal_unlocked", done, _slots_time(), "goal_unlocked:905")
	var held: bool = g.updates == u0
	var cursor_replay: bool = relay._last_seq == last_seq and _slots_cursor_file() == str(last_seq)
	relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())
	# 905 was never seen live or on a seq-0 frame: its replayed unlock is stored
	# and finished, not drawn (the goal_unlocked after it is then ignored).
	var newest: bool = g.current_goal_id() == 905 and g.is_unlocked() and is_equal_approx(g.progress_ratio(), 1.0) \
		and not g.is_showing() and g.updates == u0 + 1 and g.replay_unlocked_skipped == rs0 + 1
	var no_moment: bool = g.unlock_moments == m0

	var cursor1 := relay._last_seq
	var file1 := _slots_cursor_file()
	var conn1 := relay._conn_seq
	var skipped1 := relay.events_skipped
	var resets1 := relay.cursor_resets
	var u1 := g.updates
	_goal_state_frame(_goal_body(906, "Live state", 300, 1000))
	var seq0_drawn: bool = g.is_showing() and g.current_goal_id() == 906 and g.current_value() == 300 \
		and g.value_text() == "300 / 1000"
	_goal_state_frame(_goal_body(906, "Live state", 320, 1000))
	_goal_state_frame(_goal_body(906, "Live state", 320, 1000))
	var seq0_all_apply: bool = g.updates == u1 + 3 and g.current_value() == 320
	var untouched: bool = relay._last_seq == cursor1 and _slots_cursor_file() == file1 and relay._conn_seq == conn1 \
		and relay.events_skipped == skipped1 and relay.cursor_resets == resets1 and cursor1 > 0

	var u2 := g.updates
	_relay_frame("goal", {"id": 906, "title": "Live state", "current": 400, "status": "active"})
	_relay_frame("goal", _goal_body(906, "Live state", 400, 0))
	_relay_frame("goal", {"id": 906, "title": "Live state", "current": "400", "target": 1000, "status": "active"})
	var malformed: bool = relay.goal_frames_invalid == inv0 + 3 and g.updates == u2 and g.current_value() == 320

	g.hold_override = 0.0
	g.hide_now()
	RS.settings.goal_bar_enabled = saved_enabled
	_goal_relay_restore(saved_relay)
	_report("goal_bar_replay_seq0", held and cursor_replay and newest and no_moment and seq0_drawn and seq0_all_apply \
		and untouched and malformed,
		"held_until_ready=%s cursor_replay=%s newest_at_ready=%s replay_no_moment=%s seq0_drawn=%s seq0_all_apply=%s cursor_untouched=%s (cursor %d file %s conn %d) malformed_ignored=%s" % [
		held, cursor_replay, newest, no_moment, seq0_drawn, seq0_all_apply, untouched, cursor1, file1, conn1, malformed])


## Config rows: toggle and position handlers set their RSSettings field and
## leave settings dirty with the debounce running (marked, not saved). Off hides
## the bar and frames only update the stored state (suppressed); on again shows
## the latest goal. mid_left moves the bar to region(mid_left). Every preset at
## 1920x1080 and 1280x720 stays on screen and clear of the event alert band
## (y 80..440), the slots glow and both thanks regions. The new rows fit the
## config window's scroll width; the settings file is in the smoke data dir.
func _test_goal_bar_settings() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var wc: RSWinConfig = RS.win_config
	var relay: RSNivekRelay = RS.nivek_relay
	var saved_enabled: bool = RS.settings.goal_bar_enabled
	var saved_position: String = RS.settings.goal_bar_position
	var saved_relay := _goal_relay_save()
	relay._ready_seen = true
	var in_smoke_dir: bool = _in_smoke_dir(RSSettings.get_settings_filepath())
	var controls: bool = wc.ck_goal_bar != null and wc.opt_goal_bar_position != null
	var pending := func() -> bool: return RS._settings_dirty and not RS._tmr_settings_save.is_stopped()

	RS._settings_dirty = false
	wc._on_ck_goal_bar_toggled(true)
	var on_ok: bool = RS.settings.goal_bar_enabled and pending.call()
	_relay_frame("goal", _goal_body(907, "Settings goal", 100, 400), "", "goal:907:100")
	var drawn: bool = g.is_showing()
	RS._settings_dirty = false
	wc._on_ck_goal_bar_toggled(false)
	var off_hides: bool = not RS.settings.goal_bar_enabled and pending.call() and not g.is_showing()
	var sup0 := g.suppressed
	_relay_frame("goal", _goal_body(907, "Settings goal", 200, 400), "", "goal:907:200")
	var off_ignored: bool = not g.is_showing() and g.suppressed == sup0 + 1 and g.current_value() == 200
	wc._on_ck_goal_bar_toggled(true)
	var back_on: bool = g.is_showing() and g.value_text() == "200 / 400"

	var vp := get_viewport().get_visible_rect().size
	RS._settings_dirty = false
	wc._on_opt_goal_bar_position_selected(1)
	var pos_ok: bool = RS.settings.goal_bar_position == RSGoalBar.PRESET_MID_LEFT and pending.call()
	var layers := _goal_layers()
	var root: Control = layers[0].get_node_or_null("goal_root") as Control if layers.size() == 1 else null
	var moved: bool = root != null and root.position.is_equal_approx(RSGoalBar.region(RSGoalBar.PRESET_MID_LEFT, vp).position)
	wc._on_opt_goal_bar_position_selected(0)
	pos_ok = pos_ok and RS.settings.goal_bar_position == RSGoalBar.PRESET_TOP_LEFT
	moved = moved and root.position.is_equal_approx(RSGoalBar.region(RSGoalBar.PRESET_TOP_LEFT, vp).position)

	var clashes: PackedStringArray = []
	for vs: Vector2 in [Vector2(1920, 1080), Vector2(1280, 720)]:
		var band := Rect2(0.0, RSEventAlerts.EVENT_ALERT_TOP, vs.x, 360.0)
		var glow: Rect2 = RSSlots.slots_layout(vs)["glow"]
		for preset: String in RSGoalBar.PRESETS:
			var r := RSGoalBar.region(preset, vs)
			var bad: PackedStringArray = []
			if not Rect2(Vector2.ZERO, vs).encloses(r):
				bad.append("offscreen")
			if r.intersects(band):
				bad.append("alerts")
			if r.intersects(glow):
				bad.append("slots")
			for tp: String in RSThanks.PRESETS:
				if r.intersects(RSThanks.region(tp, vs)):
					bad.append("thanks_" + tp)
			if not bad.is_empty():
				clashes.append("%s@%dx%d:%s" % [preset, vs.x, vs.y, "+".join(bad)])
	var regions_ok: bool = clashes.is_empty()

	var row_pos: Control = (wc.opt_goal_bar_position.get_parent() as Control) if controls else null
	var rows_w: float = maxf(wc.ck_goal_bar.get_combined_minimum_size().x, row_pos.get_combined_minimum_size().x) if controls else 9999.0
	var width_ok: bool = rows_w < 400.0 and wc.content_min_width() <= wc.scroll_viewport_width()

	g.hide_now()
	g.set_position_preset(saved_position)
	RS.settings.goal_bar_enabled = saved_enabled
	g.apply_settings()
	_goal_relay_restore(saved_relay)
	_report("goal_bar_settings", controls and on_ok and drawn and off_hides and off_ignored and back_on and pos_ok \
		and moved and regions_ok and width_ok and in_smoke_dir,
		"controls=%s toggle_on=%s drawn=%s off_hides=%s off_stores_state=%s back_on_shows_latest=%s position=%s moved=%s regions_ok=%s%s rows_min_w=%.1f width_ok=%s settings_in_smoke_dir=%s" % [
		controls, on_ok, drawn, off_hides, off_ignored, back_on, pos_ok, moved, regions_ok,
		"" if regions_ok else " (%s)" % ",".join(clashes), rows_w, width_ok, in_smoke_dir])


## Stale replays (server ts an hour old, past RSGoalBar.REPLAY_STALE_S), each
## after a simulated reconnect: (a) goal 908 active replayed before ready -> at
## ready its state is stored (id, current) but not drawn, no unlock moment,
## counted in stale_replays (not suppressed); (e) the bar off and on again does
## not show it; (d) nivek's seq-0 state frame for 908 draws it, cursor and
## cursor file untouched; (b) goal 909 unlocked plus its goal_unlocked replayed
## -> stored, the bar showing 908 is hidden, no moment, no hold; (c) goal 910
## replayed 120 s ago still draws as before.
func _test_goal_bar_stale_replay() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var relay: RSNivekRelay = RS.nivek_relay
	var saved_enabled: bool = RS.settings.goal_bar_enabled
	var saved_relay := _goal_relay_save()
	RS.settings.goal_bar_enabled = true
	g.hold_override = 0.5
	g.hide_now()
	var m0 := g.unlock_moments
	var st0 := g.stale_replays
	var sup0 := g.suppressed
	var send_ready := func() -> void: relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())

	relay._reset_connection_state()
	_relay_frame("goal", _goal_body(908, "Stale goal", 10, 100), _slots_time(-3700), "goal:908:10")
	_relay_frame("goal", _goal_body(908, "Stale goal", 40, 100), _slots_time(-3600), "goal:908:40")
	send_ready.call()
	var active_stored: bool = g.current_goal_id() == 908 and g.current_value() == 40 and not g.is_unlocked() \
		and not g.is_showing() and g.stale_replays == st0 + 1 and g.unlock_moments == m0 and g.suppressed == sup0
	RS.settings.goal_bar_enabled = false
	g.apply_settings()
	RS.settings.goal_bar_enabled = true
	g.apply_settings()
	var toggle_hidden: bool = not g.is_showing() and g.current_goal_id() == 908

	var cursor1 := relay._last_seq
	var file1 := _slots_cursor_file()
	_goal_state_frame(_goal_body(908, "Stale goal", 40, 100))
	var seq0_draws: bool = g.is_showing() and g.current_goal_id() == 908 and g.value_text() == "40 / 100"
	var cursor_untouched: bool = relay._last_seq == cursor1 and _slots_cursor_file() == file1 and cursor1 > 0

	relay._reset_connection_state()
	var done := _goal_body(909, "Stale done", 100, 100, "unlocked", "smoke_stale_effect")
	_relay_frame("goal", done, _slots_time(-3600), "goal:909:100")
	_relay_frame("goal_unlocked", done, _slots_time(-3600), "goal_unlocked:909")
	send_ready.call()
	var unlocked_stored: bool = g.current_goal_id() == 909 and g.is_unlocked() and not g.is_showing() \
		and g.unlock_moments == m0 and g._holding_id != 909 and g.stale_replays == st0 + 2

	relay._reset_connection_state()
	_relay_frame("goal", _goal_body(910, "Recent goal", 30, 100), _slots_time(-120), "goal:910:30")
	send_ready.call()
	var recent_drawn: bool = g.is_showing() and g.current_goal_id() == 910 and g.value_text() == "30 / 100" \
		and g.stale_replays == st0 + 2

	g.hold_override = 0.0
	g.hide_now()
	RS.settings.goal_bar_enabled = saved_enabled
	g.apply_settings()
	_goal_relay_restore(saved_relay)
	_report("goal_bar_stale_replay", active_stored and toggle_hidden and seq0_draws and cursor_untouched \
		and unlocked_stored and recent_drawn,
		"stale_active_stored_hidden=%s toggle_stays_hidden=%s seq0_draws=%s cursor_untouched=%s stale_unlocked_hidden=%s recent_replay_drawn=%s stale_replays=%d" % [
		active_stored, toggle_hidden, seq0_draws, cursor_untouched, unlocked_stored, recent_drawn, g.stale_replays - st0])


# ============================ goal unlock =====================================
# RSGoalUnlock (RS.goal_unlock): bundles are shortened with seconds_scale, the
# chaos beans with beans_override. Each check saves what it changes.

## A live unlock for goal `id` (fresh ts unless ts_offset_s): active 90/100,
## the unlocked state, then goal_unlocked, with `top` as its top_contributor
## unless top is null.
func _unlock_frames(id: int, title: String, key: String, top: Variant = null, ts_offset_s: int = 0) -> void:
	var done := _goal_body(id, title, 100, 100, "unlocked", key)
	var unlocked := done.duplicate()
	if top != null:
		unlocked["top_contributor"] = top
	_relay_frame("goal", _goal_body(id, title, 90, 100, "active", key), _slots_time(ts_offset_s), "goal:%d:90" % id)
	_relay_frame("goal", done, _slots_time(ts_offset_s), "goal:%d:100" % id)
	_relay_frame("goal_unlocked", unlocked, _slots_time(ts_offset_s), "goal_unlocked:%d" % id)


func _unlock_save() -> Dictionary:
	var s: RSSettings = RS.settings
	return {"settings": {"goal_bar_enabled": s.goal_bar_enabled,
		"goal_unlock_effects_enabled": s.goal_unlock_effects_enabled,
		"goal_unlock_thanks_enabled": s.goal_unlock_thanks_enabled,
		"thanks_enabled": s.thanks_enabled, "thanks_min_bits": s.thanks_min_bits},
		"relay": _goal_relay_save()}


func _unlock_restore(saved: Dictionary) -> void:
	var st: Dictionary = saved["settings"]
	for k: String in st:
		RS.settings.set(k, st[k])
	_goal_relay_restore(saved["relay"])
	RS.goal_bar.hold_override = 0.0
	RS.goal_bar.hide_now()
	RS.goal_bar.apply_settings()
	RS.goal_unlock.seconds_scale = 1.0
	RS.goal_unlock.beans_override = 0
	RS.goal_unlock.queue.gap_s = RSGoalUnlock.QUEUE_GAP_S
	RS.physic_scene.gravity_ramp_s = RSPhysicsScene.GRAVITY_RAMP_S
	RS.thanks.seconds_override = 0.0


## Chaos checks only (undone by _unlock_restore): the queue's gap after a bundle
## and zero-G's gravity ramp back (unscaled 5 s otherwise, which the chaos checks
## would sit out three times) are shortened. Neither is what these checks test.
const CHAOS_TEST_QUEUE_GAP_S := 0.1
const CHAOS_TEST_GRAVITY_RAMP_S := 0.3


func _chaos_test_timing() -> void:
	RS.goal_unlock.queue.gap_s = CHAOS_TEST_QUEUE_GAP_S
	RS.physic_scene.gravity_ramp_s = CHAOS_TEST_GRAVITY_RAMP_S


## The snow material's "rows" (SNOW_BOOST raises it while chaos owns the snow).
func _snow_rows() -> float:
	var mat := RS.manadono_snow.material as ShaderMaterial
	return float(mat.get_shader_parameter("rows")) if mat != null else -1.0


## The physics scene's bottom fire node is shown.
func _fire_visible() -> bool:
	var fire := RS.physic_scene.get_node_or_null("fire") as CanvasItem
	return fire != null and fire.visible


## Live unlock with effect_key "chaos" (bundle scaled to 0.15 = 2.4 s, 27 beans,
## i.e. 3 per wave): the "chaos" entry runs once through the registry (accepted,
## queue busy), speed lines + boosted snow show, zero-G starts, every step of
## CHAOS_PLAN runs in order (9 bean waves, 9 shakes, 2 zero-G, the fire), the
## beans arrive in bean_waves() waves of <= WAVE_MAX that add up to the target,
## the shakes apply their impulses, and near the end (end - 15 %) the speed
## lines, boosted snow and the bundle's fire are still on. The bundle ends within
## its bounded duration (effect_finished); speed lines, snow, snow boost and fire
## are cleared; the body count peaks within the cap and the end cleanup frees
## every chaos bean (count back to the start). The shipped constants:
## CHAOS_BEANS 840 under the cap, waves of <= WAVE_MAX at full size, shakes
## stronger than !shake. The same unlock again (relay frame, then the handler
## directly) runs nothing; with the setting off an unlock runs nothing. Nuke
## lockout (scaled to 0.05 = 0.8 s): with is_nuking set, every physics step
## (beans, zero-G, shake, fire) is skipped and no body spawns. Gravity is back to
## default before the end. Wave / bean / impulse counts are read at the first
## bundle's end (the lockout run resets them). Timing hooks: _chaos_test_timing.
func _test_goal_unlock_chaos() -> void:
	_begin()
	var u: RSGoalUnlock = RS.goal_unlock
	var ps: RSPhysicsScene = RS.physic_scene
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not ps.is_nuking and not RS.manadono_snow.visible and not u.is_busy(), 15.0)
	RS.settings.goal_bar_enabled = true
	RS.settings.goal_unlock_effects_enabled = true
	RS.settings.goal_unlock_thanks_enabled = false
	RS.goal_bar.hold_override = 0.5
	RS.nivek_relay._ready_seen = true
	u.seconds_scale = 0.15
	u.beans_override = 27
	_chaos_test_timing()
	var finished: Array[String] = []
	var on_finished := func(k: String) -> void: finished.append(k)
	u.effect_finished.connect(on_finished)
	var c0 := u.chaos_runs
	var a0 := u.accepted
	await _settle()
	var b0 := _bodies()
	var peak := [b0]
	var on_count := func(c: int) -> void: peak[0] = maxi(peak[0], c)
	ps.count_updated.connect(on_count)
	var rows0 := _snow_rows()
	var waves := RSGoalUnlock.bean_waves()
	var full_wave: int = ceili(float(RSGoalUnlock.CHAOS_BEANS) / waves)
	var consts_ok: bool = RSGoalUnlock.CHAOS_BEANS == 840 and waves >= 5 \
		and full_wave <= RSGoalUnlock.WAVE_MAX and RSGoalUnlock.CHAOS_BEANS < ps.SHARD_BODIES_CAP \
		and RSGoalUnlock.SHAKE_IMPULSE > 100.0
	var t0 := Time.get_ticks_msec()

	_unlock_frames(911, "Chaos goal", RSGoalUnlock.KEY_CHAOS)
	var started: bool = u.chaos_runs == c0 + 1 and u.accepted == a0 + 1 and u.is_busy()
	var visuals_on: bool = u.is_speed_lines_showing() and RS.manadono_snow.visible \
		and u.is_snow_boosted() and is_equal_approx(_snow_rows(), float(RSGoalUnlock.SNOW_BOOST["rows"]))
	# The material must carry its noise texture and a semi-transparent colour:
	# without them the full-screen rect renders as an opaque black vignette.
	var speed_rect := u.speed_lines_rect()
	var speed_mat: ShaderMaterial = null
	if speed_rect != null:
		speed_mat = speed_rect.material as ShaderMaterial
	var speed_noise_ok := false
	var speed_alpha := -1.0
	if speed_mat != null:
		speed_noise_ok = speed_mat.get_shader_parameter("noise") is Texture2D
		var lc: Variant = speed_mat.get_shader_parameter("line_color")
		if lc is Color:
			speed_alpha = (lc as Color).a
	# Semi-transparent (never an opaque vignette), turned up from the old 0.55.
	var speed_mat_ok: bool = speed_mat != null and speed_noise_ok and speed_alpha > 0.0 and speed_alpha <= 0.75
	var zero_g: bool = await _until(func(): return is_zero_approx(_gravity()), u.chaos_s())
	# Near the end (end - 15 % of the bundle; end - 1 s at full length is 94 %):
	# speed lines, boosted snow and the bundle's fire (from 45 %) still on.
	var late_at_ms := t0 + int(u.chaos_s() * 0.85 * 1000.0)
	await _until(func(): return Time.get_ticks_msec() >= late_at_ms, u.chaos_s())
	var late_on: bool = u.is_speed_lines_showing() and RS.manadono_snow.visible and u.is_snow_boosted() \
		and u.is_fire_showing() and _fire_visible() and finished.is_empty()
	var done: bool = await _until(func(): return finished.size() == 1 and not u.is_busy(), u.chaos_s() + 3.0)
	var secs := (Time.get_ticks_msec() - t0) / 1000.0
	var chaos_secs := u.chaos_s()
	var bounded: bool = done and finished[0] == RSGoalUnlock.KEY_CHAOS and secs <= chaos_secs + 1.0
	var want := PackedStringArray(["speed_lines", "snow", "beans",
		"beans", "beans", "shake", "beans",
		"zero_g", "beans", "beans", "shake",
		"beans", "beans", "shake", "beans",
		"shake", "fire", "zero_g", "shake",
		"shake", "shake", "shake", "shake"])
	var steps_ok: bool = u.last_steps == want and u.last_skipped.is_empty()
	var steps_desc := ",".join(u.last_steps)
	# Waves: one per STEP_BEANS entry, each <= WAVE_MAX, adding up to the target.
	# Recorded now, at the bundle's end: the nuke lockout run below starts a new
	# bundle, which resets last_wave_sizes / last_beans_spawned / last_shake_pulses.
	var wave_sizes := u.last_wave_sizes.duplicate()
	var spawned := u.last_beans_spawned
	var pulses := u.last_shake_pulses
	var wave_sum := 0
	var wave_max := 0
	for n: int in wave_sizes:
		wave_sum += n
		wave_max = maxi(wave_max, n)
	var waves_ok: bool = wave_sizes.size() == waves and wave_sum == 27 \
		and wave_max <= RSGoalUnlock.WAVE_MAX and spawned == 27
	var shakes := 0
	for s: String in u.last_steps:
		if s == "shake":
			shakes += 1
	# At 2.4 s the last one or two shakes (80 / 90 %) are cut short by the end.
	var shakes_ok: bool = shakes == 9 and pulses >= 6 * RSGoalUnlock.SHAKE_PULSES
	var cleared: bool = not u.is_speed_lines_showing() and not RS.manadono_snow.visible \
		and not u.is_snow_boosted() and is_equal_approx(_snow_rows(), rows0) \
		and not u.is_fire_showing() and not _fire_visible()
	await _settle()
	ps.count_updated.disconnect(on_count)
	var b1 := _bodies()
	# The beans came (peak above the start, within the cap) and the end cleanup
	# freed them all again (back to the start).
	var freed_n := u.last_beans_cleared # the lockout run below resets it
	var bodies_ok: bool = peak[0] > b0 and peak[0] <= ps.SHARD_BODIES_CAP and b1 == b0 \
		and freed_n == spawned

	var runs1 := u.chaos_runs
	var d0 := u.duplicates
	_relay_frame("goal_unlocked", _goal_body(911, "Chaos goal", 100, 100, "unlocked", RSGoalUnlock.KEY_CHAOS), _slots_time(), "goal_unlocked:911")
	u.on_unlock_moment(RSGoalUnlock.KEY_CHAOS)
	var no_rerun: bool = u.chaos_runs == runs1 and u.duplicates == d0 + 1 and not u.is_busy()

	RS.settings.goal_unlock_effects_enabled = false
	var s0 := u.suppressed
	_unlock_frames(912, "Off goal", RSGoalUnlock.KEY_CHAOS)
	var off_ok: bool = u.suppressed == s0 + 1 and u.chaos_runs == runs1 and not u.is_busy() and not u.is_speed_lines_showing()
	RS.settings.goal_unlock_effects_enabled = true

	ps.is_nuking = true
	var nb := _bodies()
	# Every physics step is skipped either way; a 0.8 s bundle is enough.
	u.seconds_scale = 0.05
	u.play(RSGoalUnlock.KEY_CHAOS)
	var nuke_done: bool = await _until(func(): return finished.size() == 2 and not u.is_busy(), u.chaos_s() + 3.0)
	ps.is_nuking = false
	var locked := 0
	for s: String in u.last_skipped:
		if s.ends_with("nuke running"):
			locked += 1
	var lockout: bool = nuke_done and u.chaos_runs == runs1 + 1 and locked == RSGoalUnlock.CHAOS_PLAN.size() - 2 \
		and u.last_steps == PackedStringArray(["speed_lines", "snow"]) and _bodies() <= nb \
		and u.last_beans_spawned == 0 and u.last_shake_pulses == 0 and not _fire_visible()

	var gravity_back: bool = await _until(func(): return is_equal_approx(_gravity(), ps.default_gravity), 10.0)
	u.effect_finished.disconnect(on_finished)
	_unlock_restore(saved)
	_report("goal_unlock_chaos", calm and consts_ok and started and visuals_on and zero_g and late_on and bounded \
		and steps_ok and waves_ok and shakes_ok and cleared and bodies_ok and no_rerun and off_ok and lockout \
		and gravity_back and speed_mat_ok,
		"calm=%s consts=%s (beans %d, %d waves of <= %d) started_via_registry=%s visuals_on=%s zero_g=%s late_on=%s ended_in=%.2fs (bundle %.2fs) bounded=%s steps=%s(%s) waves=%s spawned=%d (%s) shakes=%d impulses=%d (%s) cleared=%s bodies %d -> peak %d -> %d (cap %d, end cleanup freed %d)=%s duplicate_no_rerun=%s off_runs_nothing=%s nuke_lockout=%s (skipped %d) gravity_back=%s speed_mat_ok=%s (shader_material=%s noise_tex=%s line_alpha=%.2f)" % [
		calm, consts_ok, RSGoalUnlock.CHAOS_BEANS, waves, full_wave, started, visuals_on, zero_g, late_on,
		secs, chaos_secs, bounded, steps_desc, steps_ok, wave_sizes, spawned, waves_ok,
		shakes, pulses, shakes_ok, cleared, b0, peak[0], b1,
		ps.SHARD_BODIES_CAP, freed_n, bodies_ok, no_rerun, off_ok, lockout, locked, gravity_back,
		speed_mat_ok, speed_mat != null, speed_noise_ok, speed_alpha])


## stop_now mid-bundle (scaled to 0.15 = 2.4 s, 216 beans = 24 per wave, 0.72 s
## each, so the waves from 16-32 % are still spawning when the fire starts at
## 45 %; the last one until 32 % + 0.72 s): stopped right after the fire shows,
## speed lines, snow, snow boost and fire are gone at once, no more beans or
## shake impulses follow (checked at least STOP_QUIET_S after the stop, once the
## queue is free), effect_finished is not emitted, the queue frees up, and
## gravity comes back on zero-G's own schedule. The beans this check spawned are
## removed after it, so the later checks don't carry the extra bodies.
const STOP_QUIET_S := 0.3


func _test_goal_unlock_chaos_stop() -> void:
	_begin()
	var u: RSGoalUnlock = RS.goal_unlock
	var ps: RSPhysicsScene = RS.physic_scene
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not ps.is_nuking and not RS.manadono_snow.visible and not u.is_busy() \
		and is_equal_approx(_gravity(), ps.default_gravity), 15.0)
	RS.settings.goal_unlock_effects_enabled = true
	u.seconds_scale = 0.15
	var beans := 216
	u.beans_override = beans
	_chaos_test_timing()
	var finished: Array[String] = []
	var on_finished := func(k: String) -> void: finished.append(k)
	u.effect_finished.connect(on_finished)
	var rows0 := _snow_rows()
	var bodies_before := {}
	for b in ps.bodies.get_children():
		bodies_before[b] = true

	var accepted: bool = u.play(RSGoalUnlock.KEY_CHAOS)
	var fire_on: bool = await _until(func(): return u.is_fire_showing() and _fire_visible(), u.chaos_s())
	var spawned_at_stop := u.last_beans_spawned
	var mid_waves: bool = spawned_at_stop > 0 and spawned_at_stop < beans
	u.stop_now()
	var stop_ms := Time.get_ticks_msec()
	var pulses_at_stop := u.last_shake_pulses
	var cleared: bool = not u.is_speed_lines_showing() and not RS.manadono_snow.visible \
		and not u.is_snow_boosted() and is_equal_approx(_snow_rows(), rows0) \
		and not u.is_fire_showing() and not _fire_visible()
	var freed: bool = await _until(func(): return not u.is_busy(), u.chaos_s() + 2.0)
	var quiet_left: float = STOP_QUIET_S - float(Time.get_ticks_msec() - stop_ms) / 1000.0
	if quiet_left > 0.0:
		await _wait(quiet_left)
	var quiet_s: float = float(Time.get_ticks_msec() - stop_ms) / 1000.0
	var halted: bool = u.last_beans_spawned == spawned_at_stop and u.last_shake_pulses == pulses_at_stop \
		and not _fire_visible() and not u.is_speed_lines_showing()
	var no_finish: bool = finished.is_empty()
	var gravity_back: bool = await _until(func(): return is_equal_approx(_gravity(), ps.default_gravity), 12.0)
	u.effect_finished.disconnect(on_finished)
	_unlock_restore(saved)
	var removed := 0
	for b in ps.bodies.get_children():
		if not bodies_before.has(b) and not b.is_queued_for_deletion():
			b.queue_free()
			removed += 1
	await get_tree().process_frame
	_report("goal_unlock_chaos_stop", calm and accepted and fire_on and mid_waves and cleared and halted \
		and freed and no_finish and gravity_back,
		"calm=%s accepted=%s fire_on=%s stopped_mid_waves=%s (%d of %d beans) cleared=%s halted=%s (beans %d, impulses %d, %.2fs after stop) queue_free=%s no_effect_finished=%s gravity_back=%s (removed %d bodies after)" % [
		calm, accepted, fire_on, mid_waves, spawned_at_stop, beans, cleared, halted, u.last_beans_spawned,
		u.last_shake_pulses, quiet_s, freed, no_finish, gravity_back, removed])


## Body cap: with room for only 10 more bodies (obj_count raised by a fake
## offset, removed again after), a 27-bean chaos bundle (scaled to 0.1) gives
## out 10 beans over its waves and obj_count never goes past SHARD_BODIES_CAP.
func _test_goal_unlock_chaos_cap() -> void:
	_begin()
	var u: RSGoalUnlock = RS.goal_unlock
	var ps: RSPhysicsScene = RS.physic_scene
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not ps.is_nuking and not RS.manadono_snow.visible and not u.is_busy() \
		and is_equal_approx(_gravity(), ps.default_gravity), 15.0)
	RS.settings.goal_unlock_effects_enabled = true
	u.seconds_scale = 0.1
	u.beans_override = 27
	_chaos_test_timing()
	var finished: Array[String] = []
	var on_finished := func(k: String) -> void: finished.append(k)
	u.effect_finished.connect(on_finished)
	var peak := [0]
	var on_count := func(c: int) -> void: peak[0] = maxi(peak[0], c)
	ps.count_updated.connect(on_count)
	var fake: int = ps.SHARD_BODIES_CAP - ps.obj_count - 10
	ps.obj_count += fake

	var accepted: bool = u.play(RSGoalUnlock.KEY_CHAOS)
	var done: bool = await _until(func(): return finished.size() == 1 and not u.is_busy(), u.chaos_s() + 3.0)
	var at_end := ps.obj_count
	var wave_sum := 0
	for n: int in u.last_wave_sizes:
		wave_sum += n
	var capped: bool = u.last_beans_spawned == 10 and wave_sum == 10 and peak[0] <= ps.SHARD_BODIES_CAP \
		and at_end <= ps.SHARD_BODIES_CAP
	ps.obj_count -= fake
	ps.count_updated.disconnect(on_count)
	var gravity_back: bool = await _until(func(): return is_equal_approx(_gravity(), ps.default_gravity), 10.0)
	u.effect_finished.disconnect(on_finished)
	_unlock_restore(saved)
	_report("goal_unlock_chaos_cap", calm and accepted and done and capped and gravity_back,
		"calm=%s accepted=%s done=%s capped=%s (spawned %d, waves %s, peak %d, end %d, cap %d) gravity_back=%s" % [
		calm, accepted, done, capped, u.last_beans_spawned, u.last_wave_sizes, peak[0], at_end,
		ps.SHARD_BODIES_CAP, gravity_back])


## End cleanup, CHAOS_CLEANUP_RUNS chaos bundles in a row (scaled to 0.1 = 1.6 s,
## 27 beans each), with one plain fake bean (not chaos's) on screen before: each
## bundle spawns its beans (peak above the baseline) and at its end frees them
## all (last_beans_cleared == last_beans_spawned), so after every end obj_count is
## back to the pre-chaos baseline (nothing piles up across runs), no body is left
## in CHAOS_BODY_GROUP, the pre-existing bean is untouched, no nuke lockout is
## left behind (is_nuking off, the next run skips no step), the speed lines and
## fire are gone, and gravity comes back to default. The marker bean is removed
## after it.
const CHAOS_CLEANUP_RUNS := 2


func _test_goal_unlock_chaos_cleanup() -> void:
	_begin()
	var u: RSGoalUnlock = RS.goal_unlock
	var ps: RSPhysicsScene = RS.physic_scene
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not ps.is_nuking and not RS.manadono_snow.visible and not u.is_busy() \
		and u.queue.gap_left_s() <= 0.0 and is_equal_approx(_gravity(), ps.default_gravity), 15.0)
	RS.settings.goal_unlock_effects_enabled = true
	u.seconds_scale = 0.1
	u.beans_override = 27
	_chaos_test_timing()
	var finished: Array[String] = []
	var on_finished := func(k: String) -> void: finished.append(k)
	u.effect_finished.connect(on_finished)
	var peak := [0]
	var on_count := func(c: int) -> void: peak[0] = maxi(peak[0], c)
	ps.count_updated.connect(on_count)

	# A bean that was on screen before chaos mode (not tagged): must survive.
	var marker_before := {}
	for b in ps.bodies.get_children():
		marker_before[b] = true
	ps.add_image_bodies(RSCustom.fake_beans_param())
	await _settle()
	var pre: Array[Node] = []
	for b in ps.bodies.get_children():
		if not b.is_queued_for_deletion():
			pre.append(b)
	var marker_ok: bool = pre.size() > marker_before.size()
	var b0 := _bodies()

	var runs_ok := true
	var desc := PackedStringArray()
	for i: int in CHAOS_CLEANUP_RUNS:
		peak[0] = _bodies()
		var accepted: bool = u.play(RSGoalUnlock.KEY_CHAOS)
		var done: bool = await _until(func(): return finished.size() == i + 1 and not u.is_busy(), u.chaos_s() + 3.0)
		var spawned := u.last_beans_spawned
		var freed := u.last_beans_cleared
		var no_lock: bool = not ps.is_nuking and u.last_skipped.is_empty()
		var visuals_gone: bool = not u.is_speed_lines_showing() and not u.is_fire_showing() and not _fire_visible()
		await _settle()
		var now := _bodies()
		var tagged := 0
		for b in ps.bodies.get_children():
			if b.is_in_group(RSGoalUnlock.CHAOS_BODY_GROUP) and not b.is_queued_for_deletion():
				tagged += 1
		var pre_alive := true
		for b in pre:
			if not is_instance_valid(b) or b.is_queued_for_deletion():
				pre_alive = false
		var ok: bool = accepted and done and finished[i] == RSGoalUnlock.KEY_CHAOS and spawned > 0 \
			and peak[0] > b0 and freed == spawned and now == b0 and tagged == 0 and pre_alive \
			and no_lock and visuals_gone
		runs_ok = runs_ok and ok
		desc.append("run %d: ok=%s spawned=%d freed=%d peak=%d end=%d tagged_left=%d pre_alive=%s no_lock=%s visuals_gone=%s" % [
			i + 1, ok, spawned, freed, peak[0], now, tagged, pre_alive, no_lock, visuals_gone])

	ps.count_updated.disconnect(on_count)
	var gravity_back: bool = await _until(func(): return is_equal_approx(_gravity(), ps.default_gravity), 10.0)
	u.effect_finished.disconnect(on_finished)
	_unlock_restore(saved)
	var removed := 0
	for b in ps.bodies.get_children():
		if not marker_before.has(b) and not b.is_queued_for_deletion():
			b.queue_free()
			removed += 1
	await get_tree().process_frame
	_report("goal_unlock_chaos_cleanup", calm and marker_ok and runs_ok and gravity_back,
		"calm=%s marker=%s baseline=%d %s gravity_back=%s (removed %d bodies after)" % [
		calm, marker_ok, b0, "; ".join(desc), gravity_back, removed])


## Unknown effect_key and empty effect_key -> the generic celebration (snow for
## celebration_s(), scaled to 0.5 s), each logged as unknown, no chaos run, the
## snow off again after each; resolve_key is case / space tolerant and exact.
## Calm also waits out the queue's gap after the previous check's bundle: the
## queue is idle (not is_busy()) during that gap, but a push then only starts
## once the gap is over, and the first unlock is checked right after the push.
func _test_goal_unlock_generic() -> void:
	_begin()
	var u: RSGoalUnlock = RS.goal_unlock
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not RS.manadono_snow.visible and not u.is_busy() \
		and u.queue.gap_left_s() <= 0.0, 15.0)
	RS.settings.goal_bar_enabled = true
	RS.settings.goal_unlock_effects_enabled = true
	RS.settings.goal_unlock_thanks_enabled = false
	RS.goal_bar.hold_override = 0.5
	RS.nivek_relay._ready_seen = true
	u.seconds_scale = 0.1
	var finished: Array[String] = []
	var on_finished := func(k: String) -> void: finished.append(k)
	u.effect_finished.connect(on_finished)
	var c0 := u.chaos_runs
	var cel0 := u.celebrations
	var k0 := u.unknown_keys

	_unlock_frames(913, "Generic goal", "smoke_unknown_effect")
	var unknown_started: bool = u.celebrations == cel0 + 1 and u.unknown_keys == k0 + 1 \
		and RS.manadono_snow.visible and u.last_steps == PackedStringArray(["snow"])
	var unknown_done: bool = await _until(func(): return finished.size() == 1 and not u.is_busy(), u.celebration_s() + 2.0)
	var snow_off1: bool = not RS.manadono_snow.visible
	_unlock_frames(914, "Empty key goal", "")
	var empty_started: bool = await _until(func(): return u.celebrations == cel0 + 2 and RS.manadono_snow.visible, 2.0)
	var empty_done: bool = await _until(func(): return finished.size() == 2 and not u.is_busy(), u.celebration_s() + 2.0)
	var snow_off2: bool = not RS.manadono_snow.visible
	var keys_ok: bool = finished.size() == 2 and finished[0] == RSGoalUnlock.KEY_CELEBRATION \
		and finished[1] == RSGoalUnlock.KEY_CELEBRATION and u.unknown_keys == k0 + 2 and u.chaos_runs == c0
	var resolve_ok: bool = RSGoalUnlock.resolve_key(" Chaos ") == RSGoalUnlock.KEY_CHAOS \
		and RSGoalUnlock.resolve_key("chaos mode") == RSGoalUnlock.KEY_CELEBRATION \
		and RSGoalUnlock.resolve_key("") == RSGoalUnlock.KEY_CELEBRATION

	u.effect_finished.disconnect(on_finished)
	_unlock_restore(saved)
	_report("goal_unlock_generic", calm and unknown_started and unknown_done and snow_off1 and empty_started \
		and empty_done and snow_off2 and keys_ok and resolve_ok,
		"calm=%s unknown_key_celebrates=%s done=%s snow_off=%s empty_key_celebrates=%s done=%s snow_off=%s finished=%s no_chaos=%s resolve_key=%s" % [
		calm, unknown_started, unknown_done, snow_off1, empty_started, empty_done, snow_off2, finished,
		u.chaos_runs == c0, resolve_ok])


## Thank-you banners (effects off, banner 0.1 s): top_contributor named /
## anonymous / empty name / absent / malformed / below thanks_min_bits -> the
## expected main line and second line, in order. Nothing for a stale live
## unlock (ts 600 s old), a replayed unlock, or with goal_unlock_thanks_enabled
## off. top_contributor_parse accepts / refuses shapes, and goal_parse without
## it keeps its six keys.
func _test_goal_unlock_thanks() -> void:
	var idle_before: bool = await _thanks_idle()
	_begin()
	var u: RSGoalUnlock = RS.goal_unlock
	var t: RSThanks = RS.thanks
	var relay: RSNivekRelay = RS.nivek_relay
	var saved := _unlock_save()
	RS.settings.goal_bar_enabled = true
	RS.settings.goal_unlock_effects_enabled = false
	RS.settings.goal_unlock_thanks_enabled = true
	RS.settings.thanks_enabled = true
	RS.settings.thanks_min_bits = 0
	RS.goal_bar.hold_override = 0.5
	relay._ready_seen = true
	t.seconds_override = 0.1
	var shown: Array[String] = []
	var on_shown := func(text: String) -> void:
		var line: String = str(t._layer.get_meta("thanks_line", "?")) if is_instance_valid(t._layer) else "?"
		shown.append("%s | %s" % [text, line])
	t.banner_shown.connect(on_shown)
	var tc0 := u.thanks_credited
	var ts0 := u.thanks_suppressed

	_unlock_frames(915, "Big Hype", "", {"name": "viewer123", "bits": 500, "anonymous": false})
	_unlock_frames(916, "Big Hype", "", {"name": "Anonymous", "bits": 100, "anonymous": true})
	_unlock_frames(917, "Big Hype", "", {"name": "", "bits": 50, "anonymous": false})
	_unlock_frames(918, "Big Hype", "")
	_unlock_frames(919, "Big Hype", "", {"name": 5, "bits": "lots"})
	RS.settings.thanks_min_bits = 200
	_unlock_frames(920, "Big Hype", "", {"name": "smallfry", "bits": 100, "anonymous": false})
	RS.settings.thanks_min_bits = 0
	var credited_ok: bool = u.thanks_credited == tc0 + 6

	var top := {"name": "late", "bits": 999, "anonymous": false}
	var m0 := RS.goal_bar.unlock_moments
	_unlock_frames(921, "Old goal", "", top, -600)
	relay._reset_connection_state()
	_unlock_frames(922, "Replayed goal", "", top)
	relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())
	var no_stale: bool = RS.goal_bar.unlock_moments == m0 and u.thanks_credited == tc0 + 6
	RS.settings.goal_unlock_thanks_enabled = false
	_unlock_frames(923, "Quiet goal", "", top)
	var off_ok: bool = u.thanks_suppressed == ts0 + 1 and u.thanks_credited == tc0 + 6
	RS.settings.goal_unlock_thanks_enabled = true

	var idle_after: bool = await _thanks_idle()
	var want: Array[String] = [
		"viewer123 topped the Big Hype goal with 500 Bits! | Thank you!",
		"An anonymous cheerer topped the Big Hype goal with 100 Bits! | Thank you!",
		"A viewer topped the Big Hype goal with 50 Bits! | Thank you!",
		"Goal unlocked: Big Hype! | Thanks, chat!",
		"Goal unlocked: Big Hype! | Thanks, chat!",
		"Goal unlocked: Big Hype! | Thanks, chat!",
	]
	var texts_ok: bool = shown == want

	var p_ok: bool = RSNivekRelay.top_contributor_parse({"name": "a", "bits": 5}) == {"name": "a", "bits": 5, "anonymous": false} \
		and RSNivekRelay.top_contributor_parse({"name": "Anonymous", "bits": 7.0, "anonymous": true}) == {"name": "Anonymous", "bits": 7, "anonymous": true} \
		and RSNivekRelay.top_contributor_parse(null).is_empty() \
		and RSNivekRelay.top_contributor_parse({"bits": 5}).is_empty() \
		and RSNivekRelay.top_contributor_parse({"name": "a", "bits": -1}).is_empty() \
		and RSNivekRelay.top_contributor_parse({"name": "a", "bits": 5, "anonymous": "yes"}).is_empty() \
		and RSNivekRelay.top_contributor_parse("a").is_empty()
	var plain := RSNivekRelay.goal_parse(_goal_body(1, "x", 1, 2))
	var bad := RSNivekRelay.goal_parse(_goal_body(1, "x", 1, 2).merged({"top_contributor": {"name": 5}}))
	var good := RSNivekRelay.goal_parse(_goal_body(1, "x", 1, 2).merged({"top_contributor": {"name": "a", "bits": 1}}))
	var parse_ok: bool = p_ok and plain.size() == 6 and bad.size() == 6 and good.size() == 7 \
		and good["top_contributor"] == {"name": "a", "bits": 1, "anonymous": false}

	t.banner_shown.disconnect(on_shown)
	_unlock_restore(saved)
	_report("goal_unlock_thanks", idle_before and credited_ok and no_stale and off_ok and idle_after and texts_ok and parse_ok,
		"credited=%d no_stale_or_replay=%s off_ok=%s idle=%s texts_ok=%s parse_ok=%s shown=%s" % [
		u.thanks_credited - tc0, no_stale, off_ok, idle_after, texts_ok, parse_ok, shown])


## Config rows: both toggles exist right below the goal bar rows, set their
## RSSettings field and leave settings dirty with the debounce running; both
## default on; the rows fit the config window's scroll width.
func _test_goal_unlock_settings() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var saved := _unlock_save()
	var controls: bool = wc.ck_goal_unlock_effects != null and wc.ck_goal_unlock_thanks != null
	var pending := func() -> bool: return RS._settings_dirty and not RS._tmr_settings_save.is_stopped()

	RS._settings_dirty = false
	wc._on_ck_goal_unlock_effects_toggled(false)
	var eff_off: bool = not RS.settings.goal_unlock_effects_enabled and pending.call()
	RS._settings_dirty = false
	wc._on_ck_goal_unlock_effects_toggled(true)
	var eff_on: bool = RS.settings.goal_unlock_effects_enabled and pending.call()
	RS._settings_dirty = false
	wc._on_ck_goal_unlock_thanks_toggled(false)
	var thx_off: bool = not RS.settings.goal_unlock_thanks_enabled and pending.call()
	RS._settings_dirty = false
	wc._on_ck_goal_unlock_thanks_toggled(true)
	var thx_on: bool = RS.settings.goal_unlock_thanks_enabled and pending.call()
	var fresh := RSSettings.new()
	var defaults: bool = fresh.goal_unlock_effects_enabled and fresh.goal_unlock_thanks_enabled

	var row_goal: Control = (wc.opt_goal_bar_position.get_parent() as Control) if controls else null
	var placed: bool = controls and wc.ck_goal_unlock_effects.get_index() == row_goal.get_index() + 1 \
		and wc.ck_goal_unlock_thanks.get_index() == row_goal.get_index() + 2
	var rows_w: float = maxf(wc.ck_goal_unlock_effects.get_combined_minimum_size().x,
		wc.ck_goal_unlock_thanks.get_combined_minimum_size().x) if controls else 9999.0
	var width_ok: bool = rows_w < 400.0 and wc.content_min_width() <= wc.scroll_viewport_width()

	_unlock_restore(saved)
	_report("goal_unlock_settings", controls and eff_off and eff_on and thx_off and thx_on and defaults and placed and width_ok,
		"controls=%s effects_toggle=%s/%s thanks_toggle=%s/%s defaults_on=%s placed=%s rows_min_w=%.1f width_ok=%s" % [
		controls, eff_off, eff_on, thx_off, thx_on, defaults, placed, rows_w, width_ok])


## Issue #59 (completed goal bar stayed on screen). Effects on (generic
## celebration scaled to 0.6 s), minimum hold 0.15 s (the celebration outlasts
## it by 0.45 s, so the bar can only still be up because of the effect):
## (a) goal 931 created 0 / 500 and unlocked live (500 / 500 + goal_unlocked):
##     UNLOCKED! shows, the bar is still up 0.15 s after the minimum hold while
##     the celebration plays, and it is gone (no goal layer left) only after the
##     celebration finished.
## (c) a simulated reconnect that re-sends 931's goal / goal_unlocked frames
##     before ready, then nivek's seq-0 state frame for 931 unlocked: the bar
##     stays hidden, no second unlock moment. A seq-0 state frame for goal 932,
##     unlocked but never seen (an overlay restart within nivek's 10 minute
##     window): stored, not drawn (state_unlocked_skipped), no moment.
## (b) new goal 933 (0 / 300): a fresh bar (title, "0 / 300", empty blue fill),
##     then 120 -> "120 / 300" and a fill at 40 % of the track once the fill
##     tween is over. Goal 934 unlocks (effects off) and new goal 935 (50 / 200)
##     arrives while 934's bar fades out (alpha down to 0.75 or below, i.e. at
##     least 0.125 s into the 0.5 s fade): the bar is rebuilt for 935 and still
##     fully visible 0.1 s after the old fade would have ended; 934 is finished,
##     so its seq-0 state frame and a reconnect replaying its frames leave 935
##     on screen.
## Waits end as soon as their condition holds; the fixed time floors left are
## the ones the checks need (minimum hold, old fade's end).
func _test_goal_bar_clear_on_unlock() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var u: RSGoalUnlock = RS.goal_unlock
	var relay: RSNivekRelay = RS.nivek_relay
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not RS.manadono_snow.visible and not u.is_busy() \
		and u.queue.gap_left_s() <= 0.0, 15.0)
	RS.settings.goal_bar_enabled = true
	RS.settings.goal_unlock_effects_enabled = true
	RS.settings.goal_unlock_thanks_enabled = false
	g.hold_override = 0.15
	g.hide_now()
	relay._ready_seen = true
	u.seconds_scale = 0.12
	# held_for_effect is sampled 0.15 s after the minimum hold; the celebration
	# must outlast that sample by a margin (0.25 s here), else it proves nothing.
	var timing_ok: bool = u.celebration_s() >= g.hold_s() + 0.4
	var finished: Array[String] = []
	var on_finished := func(k: String) -> void: finished.append(k)
	u.effect_finished.connect(on_finished)
	var m0 := g.unlock_moments
	var send_ready := func() -> void: relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())

	# (a) unlock clears the completed bar, after the unlock effect.
	var done := _goal_body(931, "Issue 59 goal", 500, 500, "unlocked", "smoke_unknown_effect")
	_relay_frame("goal", _goal_body(931, "Issue 59 goal", 0, 500, "active", "smoke_unknown_effect"), _slots_time(), "goal:931:active")
	var t0 := Time.get_ticks_msec()
	_relay_frame("goal", done, _slots_time(), "goal:931:500")
	_relay_frame("goal_unlocked", done, _slots_time(), "goal_unlocked:931")
	var unlocked_shown: bool = g.is_showing() and g.value_text() == RSGoalBar.UNLOCKED_TEXT \
		and g.unlock_moments == m0 + 1 and u.is_busy()
	var after_min_ms := t0 + int((g.hold_s() + 0.15) * 1000.0)
	await _until(func(): return Time.get_ticks_msec() >= after_min_ms, g.hold_s() + 1.0)
	var held_for_effect: bool = g.is_showing() and u.is_busy() and finished.is_empty()
	# Checked the moment the bar is gone: the celebration has already finished.
	var clear_timeout_s: float = u.celebration_s() + RSGoalBar.EFFECT_POLL_S + RSGoalBar.FADE_OUT_S + 3.0
	var cleared: bool = await _until(func(): return not g.is_showing(), clear_timeout_s)
	var cleared_after_effect: bool = cleared and finished.size() == 1 \
		and finished[0] == RSGoalUnlock.KEY_CELEBRATION and not u.is_busy()
	await _physics_frames(2)
	var no_layers: bool = _goal_layers().is_empty()

	# (c) reconnect / replay / state frame do not bring 931 back.
	relay._reset_connection_state()
	_relay_frame("goal", done, _slots_time(), "goal:931:500")
	_relay_frame("goal_unlocked", done, _slots_time(), "goal_unlocked:931")
	send_ready.call()
	_goal_state_frame(done)
	var replay_hidden: bool = not g.is_showing() and g.unlock_moments == m0 + 1 and _goal_layers().is_empty()
	var sk0 := g.state_unlocked_skipped
	_goal_state_frame(_goal_body(932, "Restart done", 300, 300, "unlocked"))
	var restart_hidden: bool = not g.is_showing() and g.current_goal_id() == 932 and g.is_unlocked() \
		and g.state_unlocked_skipped == sk0 + 1 and g.unlock_moments == m0 + 1
	_goal_state_frame(_goal_body(932, "Restart done", 300, 300, "unlocked"))
	var restart_stays: bool = not g.is_showing() and g.state_unlocked_skipped == sk0 + 1

	# (b) a new goal shows a fresh bar with correct progress.
	_relay_frame("goal", _goal_body(933, "Fresh goal", 0, 300), _slots_time(), "goal:933:active")
	var fresh: bool = g.is_showing() and g.current_goal_id() == 933 and g.current_title() == "Fresh goal" \
		and g.value_text() == "0 / 300" and is_zero_approx(g.progress_ratio()) and not g.is_unlocked() \
		and g._fill.color == RSGoalBar.FILL_COLOR and is_zero_approx(g._fill.size.x)
	_relay_frame("goal", _goal_body(933, "Fresh goal", 120, 300), _slots_time(), "goal:933:120")
	# Until the fill tween (and the fade-in) is over, then read the end state.
	# A bar that is gone ends the wait at once (progress_ok is then false).
	await _until(func(): return not g.is_showing() or (not (g._fill_tween != null and g._fill_tween.is_running()) \
		and is_equal_approx(g._root.modulate.a, 1.0)), RSGoalBar.FILL_TWEEN_S + 1.0)
	var progress_ok: bool = g.is_showing() and g.value_text() == "120 / 300" \
		and is_equal_approx(g.progress_ratio(), 0.4) \
		and absf(g._fill.size.x - g._track.size.x * 0.4) < 1.0 and is_equal_approx(g._root.modulate.a, 1.0)

	RS.settings.goal_unlock_effects_enabled = false
	var done934 := _goal_body(934, "Short goal", 100, 100, "unlocked")
	_relay_frame("goal", done934, _slots_time(), "goal:934:100")
	_relay_frame("goal_unlocked", done934, _slots_time(), "goal_unlocked:934")
	# Into the fade (sine in-out, FADE_OUT_S): alpha <= 0.75 is >= a third of it
	# in, with up to two thirds of it left.
	await _until(func(): return g.is_showing() and g.current_goal_id() == 934 \
		and g._root.modulate.a <= 0.75, g.hold_s() + 2.0)
	var fading_ms := Time.get_ticks_msec()
	var was_fading: bool = g.is_showing() and g.current_goal_id() == 934 and g._root.modulate.a < 1.0
	_relay_frame("goal", _goal_body(935, "Next goal", 50, 200), _slots_time(), "goal:935:active")
	# The old fade started before fading_ms, so it would be over by
	# fading_ms + FADE_OUT_S; the new bar's fade-in (from now) by then too.
	var past_old_fade_ms := fading_ms + int((maxf(RSGoalBar.FADE_OUT_S, RSGoalBar.FADE_IN_S) + 0.1) * 1000.0)
	await _until(func(): return Time.get_ticks_msec() >= past_old_fade_ms, RSGoalBar.FADE_OUT_S + 1.0)
	var next_ok: bool = g.is_showing() and g.current_goal_id() == 935 and g.value_text() == "50 / 200" \
		and is_equal_approx(g.progress_ratio(), 0.25) and g._fill.color == RSGoalBar.FILL_COLOR \
		and is_equal_approx(g._root.modulate.a, 1.0) and _goal_layers().size() == 1
	var u1 := g.updates
	_goal_state_frame(done934)
	relay._reset_connection_state()
	_relay_frame("goal", done934, _slots_time(), "goal:934:100")
	_relay_frame("goal_unlocked", done934, _slots_time(), "goal_unlocked:934")
	send_ready.call()
	var old_stays_gone: bool = g.is_showing() and g.current_goal_id() == 935 and g.value_text() == "50 / 200" \
		and g.updates == u1 and _goal_layers().size() == 1

	u.effect_finished.disconnect(on_finished)
	_unlock_restore(saved)
	_report("goal_bar_clear_on_unlock", calm and timing_ok and unlocked_shown and held_for_effect and cleared_after_effect \
		and no_layers and replay_hidden and restart_hidden and restart_stays and fresh and progress_ok \
		and was_fading and next_ok and old_stays_gone,
		"calm=%s timing_ok=%s unlocked_shown=%s held_for_effect=%s cleared_after_effect=%s no_layers=%s replay_hidden=%s restart_state_hidden=%s restart_stays=%s fresh_bar=%s progress=%s was_fading=%s new_goal_mid_fade=%s old_stays_gone=%s finished=%s" % [
		calm, timing_ok, unlocked_shown, held_for_effect, cleared_after_effect, no_layers, replay_hidden, restart_hidden,
		restart_stays, fresh, progress_ok, was_fading, next_ok, old_stays_gone, finished])


## Hold cap (review low of #64): with no hold_override, max_hold_s() is
## RSGoalBar.UNLOCKED_MAX_HOLD_S and covers RSGoalUnlock's worst queue: one
## running chaos bundle plus QUEUE_CAP waiting ones, each up to its watchdog
## (CHAOS_S + WATCHDOG_MARGIN_S), with QUEUE_GAP_S between them (64 s).
func _test_goal_bar_hold_cap() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var saved_override := g.hold_override
	g.hold_override = 0.0
	var worst: float = float(RSGoalUnlock.QUEUE_CAP + 1) * (RSGoalUnlock.CHAOS_S + RSGoalUnlock.WATCHDOG_MARGIN_S) \
		+ float(RSGoalUnlock.QUEUE_CAP) * RSGoalUnlock.QUEUE_GAP_S
	var max_hold := g.max_hold_s()
	var ok: bool = is_equal_approx(max_hold, RSGoalBar.UNLOCKED_MAX_HOLD_S) and max_hold >= worst and worst >= 64.0
	g.hold_override = saved_override
	_report("goal_bar_hold_cap", ok, "max_hold_s=%.1f UNLOCKED_MAX_HOLD_S=%.1f worst_queue_s=%.1f" % [
		max_hold, RSGoalBar.UNLOCKED_MAX_HOLD_S, worst])


## Two goals unlock back to back. Effects on, unknown effect_key (generic
## celebration scaled to 0.12 = 0.6 s), minimum hold 0.15 s: goal 940 unlocks
## live, then goal 941 straight after while 940's celebration still plays ->
## 941's bundle waits in RSGoalUnlock's queue (one waiting), two unlock moments,
## the bar shows 941 UNLOCKED! and 940 is finished (replaced while unlocked).
## The bar is still up after the first celebration finished (effects busy) and
## hides only after both finished; a seq-0 state frame for 940 then does not
## bring it back. Waits end as soon as their condition holds.
func _test_goal_bar_queued_unlock() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var u: RSGoalUnlock = RS.goal_unlock
	var relay: RSNivekRelay = RS.nivek_relay
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not RS.manadono_snow.visible and not u.is_busy() \
		and u.queue.gap_left_s() <= 0.0, 15.0)
	RS.settings.goal_bar_enabled = true
	RS.settings.goal_unlock_effects_enabled = true
	RS.settings.goal_unlock_thanks_enabled = false
	g.hold_override = 0.15
	g.hide_now()
	relay._ready_seen = true
	u.seconds_scale = 0.12
	# The first celebration alone outlasts the minimum hold, so a bar still up
	# when it finishes is held by the effect, not by hold_s().
	var timing_ok: bool = u.celebration_s() >= g.hold_s() + 0.4
	var finished: Array[String] = []
	var on_finished := func(k: String) -> void: finished.append(k)
	u.effect_finished.connect(on_finished)
	var m0 := g.unlock_moments
	var a0 := u.accepted

	_unlock_frames(940, "First goal", "smoke_unknown_effect")
	_unlock_frames(941, "Second goal", "smoke_unknown_effect")
	var queued: bool = g.unlock_moments == m0 + 2 and u.accepted == a0 + 2 and u.queue.waiting_count() == 1 \
		and u.is_busy()
	var second_shown: bool = g.is_showing() and g.current_goal_id() == 941 and g.is_unlocked() \
		and g.value_text() == RSGoalBar.UNLOCKED_TEXT and g._finished_ids.has(940) and _goal_layers().size() == 1
	await _until(func(): return not finished.is_empty(), u.celebration_s() + 2.0)
	var held_mid: bool = finished.size() == 1 and g.is_showing() and g.current_goal_id() == 941 and u.is_busy()
	var clear_timeout_s: float = 2.0 * u.celebration_s() + RSGoalUnlock.QUEUE_GAP_S + RSGoalBar.EFFECT_POLL_S \
		+ RSGoalBar.FADE_OUT_S + 3.0
	var cleared: bool = await _until(func(): return not g.is_showing(), clear_timeout_s)
	var cleared_after_both: bool = cleared and finished.size() == 2 and not u.is_busy()
	var i0 := g.ignored
	_goal_state_frame(_goal_body(940, "First goal", 100, 100, "unlocked", "smoke_unknown_effect"))
	var first_stays_gone: bool = not g.is_showing() and g.ignored == i0 + 1 and g.unlock_moments == m0 + 2

	u.effect_finished.disconnect(on_finished)
	_unlock_restore(saved)
	_report("goal_bar_queued_unlock", calm and timing_ok and queued and second_shown and held_mid and cleared_after_both \
		and first_stays_gone,
		"calm=%s timing_ok=%s one_waiting=%s second_shown=%s held_while_busy=%s cleared_after_both=%s seq0_first_ignored=%s moments=%d finished=%s" % [
		calm, timing_ok, queued, second_shown, held_mid, cleared_after_both, first_stays_gone, g.unlock_moments - m0, finished])


## Replayed unlocks after a (simulated) reconnect, review low of #64:
## (a) goal 942 was never seen by this run; its goal / goal_unlocked frames are
##     replayed ~60 s old (not stale) before ready -> stored and unlocked, but
##     not drawn: no layer, no unlock moment, no hold, replay_unlocked_skipped
##     +1 (state_unlocked_skipped unchanged). A later seq-0 frame for 942 is
##     ignored.
## (b) goal 944, active and never seen, replayed the same way: drawn (the skip
##     is for unlocked goals only).
## (c) control: goal 943 shown live, then a reconnect replays its unlock ->
##     drawn and held (100 / 100, no unlock moment), then hidden after the hold.
## (d) restart: a fresh RSGoalBar (nothing seen, nothing finished), with no
##     replayed frames or after a replayed unlock it skipped, draws the active
##     goal of nivek's seq-0 state frame.
func _test_goal_bar_replay_unseen_unlocked() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var u: RSGoalUnlock = RS.goal_unlock
	var relay: RSNivekRelay = RS.nivek_relay
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not u.is_busy(), 15.0)
	RS.settings.goal_bar_enabled = true
	RS.settings.goal_unlock_effects_enabled = false
	RS.settings.goal_unlock_thanks_enabled = false
	g.hold_override = 0.15
	g.hide_now()
	var m0 := g.unlock_moments
	var rs0 := g.replay_unlocked_skipped
	var ss0 := g.state_unlocked_skipped
	var send_ready := func() -> void: relay._on_message(JSON.stringify({"type": "ready"}).to_utf8_buffer())

	# (a) unseen goal's replayed unlock: stored, not drawn.
	relay._reset_connection_state()
	var done942 := _goal_body(942, "Missed goal", 200, 200, "unlocked", "smoke_unknown_effect")
	_relay_frame("goal", done942, _slots_time(-60), "goal:942:200")
	_relay_frame("goal_unlocked", done942, _slots_time(-60), "goal_unlocked:942")
	send_ready.call()
	var unseen_skipped: bool = g.current_goal_id() == 942 and g.is_unlocked() and not g.is_showing() \
		and _goal_layers().is_empty() and g.unlock_moments == m0 and g._holding_id != 942 \
		and g.replay_unlocked_skipped == rs0 + 1 and g.state_unlocked_skipped == ss0
	var u0 := g.updates
	var i0 := g.ignored
	_goal_state_frame(done942)
	var seq0_ignored: bool = not g.is_showing() and g.updates == u0 and g.ignored == i0 + 1 \
		and g.state_unlocked_skipped == ss0

	# (b) an active goal this run never saw is drawn from a replay as before.
	relay._reset_connection_state()
	_relay_frame("goal", _goal_body(944, "Replayed active", 30, 100), _slots_time(-60), "goal:944:30")
	send_ready.call()
	var active_drawn: bool = g.is_showing() and g.current_goal_id() == 944 and g.value_text() == "30 / 100" \
		and g.replay_unlocked_skipped == rs0 + 1

	# (c) a goal seen live before the reconnect still shows its replayed unlock.
	_relay_frame("goal", _goal_body(943, "Seen goal", 90, 100), _slots_time(), "goal:943:90")
	var seen_live: bool = g.is_showing() and g.current_goal_id() == 943
	relay._reset_connection_state()
	var done943 := _goal_body(943, "Seen goal", 100, 100, "unlocked", "smoke_unknown_effect")
	_relay_frame("goal", done943, _slots_time(-60), "goal:943:100")
	_relay_frame("goal_unlocked", done943, _slots_time(-60), "goal_unlocked:943")
	send_ready.call()
	var seen_drawn: bool = seen_live and g.is_showing() and g.current_goal_id() == 943 and g.is_unlocked() \
		and g.value_text() == "100 / 100" and g._holding_id == 943 and g.unlock_moments == m0 \
		and g.replay_unlocked_skipped == rs0 + 1
	var seen_cleared: bool = await _until(func(): return not g.is_showing(), g.hold_s() + RSGoalBar.FADE_OUT_S + 2.0)

	# (d) restart: a fresh bar draws the active goal of the seq-0 state frame.
	var restart_marks: PackedStringArray = []
	var restart_ok := true
	for skip_first: bool in [false, true]:
		var fresh := RSGoalBar.new()
		add_child(fresh)
		if skip_first:
			var replay_meta := {"replay": true, "seq": 50, "id": "goal:946:100",
				"ts": Time.get_unix_time_from_system() - 60.0}
			var done946 := _goal_body(946, "Before restart", 100, 100, "unlocked")
			fresh.on_goal_updated(done946, replay_meta)
			fresh.on_goal_unlocked(done946, replay_meta)
		var skipped_ok: bool = fresh.replay_unlocked_skipped == (1 if skip_first else 0) and not fresh.is_showing() \
			and fresh.unlock_moments == 0
		fresh.on_goal_updated(_goal_body(947, "Still running", 300, 1000),
			{"replay": false, "seq": 0, "id": "goal_state:947:300", "ts": -1.0})
		var drawn: bool = fresh.is_showing() and fresh.current_goal_id() == 947 and fresh.value_text() == "300 / 1000" \
			and fresh.shown == 1
		restart_ok = restart_ok and skipped_ok and drawn
		restart_marks.append("%s:skipped=%s,seq0_drawn=%s" % ["after_skip" if skip_first else "no_replay", skipped_ok, drawn])
		fresh.hide_now()
		fresh.queue_free()
	await _physics_frames(2)

	_unlock_restore(saved)
	_report("goal_bar_replay_unseen_unlocked", calm and unseen_skipped and seq0_ignored and active_drawn and seen_drawn \
		and seen_cleared and restart_ok,
		"calm=%s unseen_unlock_not_drawn=%s seq0_ignored=%s unseen_active_drawn=%s seen_unlock_drawn_held=%s seen_cleared=%s restart=%s replay_unlocked_skipped=%d" % [
		calm, unseen_skipped, seq0_ignored, active_drawn, seen_drawn, seen_cleared, " ".join(restart_marks),
		g.replay_unlocked_skipped - rs0])


## Fade-out after unlock (feat/goal-bar-fadeout): effects off, 0.15 s minimum
## hold. Goal 950 unlocks live; once the hold is over the bar fades out over
## FADE_OUT_S (1.5..2.5 s): halfway it is still shown, part see-through, then it
## is hidden (no layer, no fade tween) about FADE_OUT_S after the fade began.
## One-and-done: 950's frames during and after the fade (live, seq-0) are
## ignored, no second moment, nothing redrawn. New goal 951 then gets a bar at
## full opacity with no fade tween left. About 3 s.
func _test_goal_bar_fade_out() -> void:
	_begin()
	var g: RSGoalBar = RS.goal_bar
	var u: RSGoalUnlock = RS.goal_unlock
	var relay: RSNivekRelay = RS.nivek_relay
	var saved := _unlock_save()
	var calm: bool = await _until(func(): return not u.is_busy(), 15.0)
	RS.settings.goal_bar_enabled = true
	RS.settings.goal_unlock_effects_enabled = false
	RS.settings.goal_unlock_thanks_enabled = false
	g.hold_override = 0.15
	g.hide_now()
	relay._ready_seen = true
	var duration_ok: bool = RSGoalBar.FADE_OUT_S >= 1.5 and RSGoalBar.FADE_OUT_S <= 2.5
	var m0 := g.unlock_moments

	var done := _goal_body(950, "Fade goal", 100, 100, "unlocked")
	_relay_frame("goal", _goal_body(950, "Fade goal", 40, 100), _slots_time(), "goal:950:40")
	_relay_frame("goal", done, _slots_time(), "goal:950:100")
	_relay_frame("goal_unlocked", done, _slots_time(), "goal_unlocked:950")
	var unlocked: bool = g.is_showing() and g.value_text() == RSGoalBar.UNLOCKED_TEXT and g.unlock_moments == m0 + 1
	# _fade_tween is set the moment the hold ends and the fade-out starts.
	var fade_began: bool = await _until(func(): return g.is_showing() and g._fade_tween != null, \
		g.hold_s() + 2.0)
	var fade_ms := Time.get_ticks_msec()
	# During the fade: frames for the finished goal are ignored (no re-arm).
	var i0 := g.ignored
	_relay_frame("goal", _goal_body(950, "Fade goal", 0, 100), _slots_time(), "goal:950:rearm")
	_relay_frame("goal_unlocked", done, _slots_time(), "goal_unlocked:950:again")
	var ignored_mid: bool = g.ignored == i0 + 2 and g.unlock_moments == m0 + 1 and g._fade_tween != null
	await _wait(RSGoalBar.FADE_OUT_S * 0.5)
	var alpha_mid: float = g._root.modulate.a if g.is_showing() else -1.0
	var mid_fade: bool = g.is_showing() and alpha_mid > 0.0 and alpha_mid < 1.0
	var hidden: bool = await _until(func(): return not g.is_showing(), RSGoalBar.FADE_OUT_S + 1.0)
	var fade_s := float(Time.get_ticks_msec() - fade_ms) / 1000.0
	# The fade began at most a frame or two before fade_ms.
	var slow: bool = hidden and fade_s >= RSGoalBar.FADE_OUT_S - 0.2 and fade_s <= RSGoalBar.FADE_OUT_S + 0.5
	await _physics_frames(2)
	var clean: bool = _goal_layers().is_empty() and g._fade_tween == null

	# After the fade: still one-and-done (live and seq-0 frames for 950).
	var i1 := g.ignored
	_relay_frame("goal", _goal_body(950, "Fade goal", 0, 100), _slots_time(), "goal:950:after")
	_goal_state_frame(done)
	var no_rearm: bool = not g.is_showing() and g.ignored == i1 + 2 and g.unlock_moments == m0 + 1 \
		and _goal_layers().is_empty()

	# A new goal: fresh bar back at full opacity, nothing of the fade left.
	_relay_frame("goal", _goal_body(951, "Next after fade", 10, 100), _slots_time(), "goal:951:10")
	var opaque: bool = await _until(func(): return g.is_showing() and is_equal_approx(g._root.modulate.a, 1.0), \
		RSGoalBar.FADE_IN_S + 1.0)
	var next_ok: bool = opaque and g.current_goal_id() == 951 and g.value_text() == "10 / 100" \
		and g._fade_tween == null and _goal_layers().size() == 1

	_unlock_restore(saved)
	_report("goal_bar_fade_out", calm and duration_ok and unlocked and fade_began and ignored_mid and mid_fade \
		and slow and clean and no_rearm and next_ok,
		"calm=%s duration_ok=%s(%.1fs) unlocked=%s fade_began=%s ignored_mid_fade=%s mid_fade=%s(alpha %.2f) hidden_after=%.2fs slow=%s clean=%s no_rearm=%s next_goal_opaque=%s" % [
		calm, duration_ok, RSGoalBar.FADE_OUT_S, unlocked, fade_began, ignored_mid, mid_fade, alpha_mid, fade_s,
		slow, clean, no_rearm, next_ok])


# ============================ diagnostics ====================================
# Opt-in diagnostics upload (RSDiagnostics; config window Advanced tab "Share
# diagnostics" + "Send diagnostics"). Every request goes to a FakeHttpServer on
# 127.0.0.1, never the real endpoint (RSDiagnostics.endpoint_override; outside
# these checks it points at DIAG_DEAD_ENDPOINT, see _on_rs_child_entered). The
# logs come from a scratch folder in the smoke data dir
# (RSDiagnostics.log_dirs_override) holding two log files full of secrets and
# names, plus a settings.tres, a media file and a .cfg that must never be read.
const DIAG_DEAD_ENDPOINT := "http://127.0.0.1:9/api/overlay/diagnostics"
const DIAG_LOG_DIR := "user://smoke_diag_logs"
# Configured values (RS.settings / Twitcher's token), written bare into the
# logs: short enough that no generic pattern catches them, so only collecting
# the real values can remove them.
const DIAG_DEVICE_TOKEN := "smkDev7Qx2Lm"
const DIAG_CLIENT_SECRET := "smkSec9Wv4Kp"
const DIAG_OBS_PASSWORD := "smkObs3Pw8"
const DIAG_REFRESH_TOKEN := "smkRef5Tk1Zq"
const DIAG_BROADCASTER := "SmokeCasterJo"
const DIAG_BROADCASTER_ID := "887766554"
const DIAG_KEEP := "SMOKE_DIAG_KEEP error 4003 Effects volume 80"
# A viewer RSUserMng has cached this session (not saved): a login, a display
# name that differs from it and an ID, written bare into the logs so only
# collect_names (RSUserMng.unknown) can remove them.
const DIAG_CACHED_LOGIN := "cachedlogin_k"
const DIAG_CACHED_DISPLAY := "ZappyDisplayQ"
const DIAG_CACHED_ID := 778899001
const DIAG_CACHED_ID_TEXT := "778899001"
const DIAG_OLDER_KEEP := "SMOKE_DIAG_OLDER_KEEP"
## Must never appear in a request body (compared case-insensitively).
const DIAG_FORBIDDEN: Array[String] = [
	DIAG_DEVICE_TOKEN, DIAG_CLIENT_SECRET, DIAG_OBS_PASSWORD, DIAG_REFRESH_TOKEN, DIAG_BROADCASTER, DIAG_BROADCASTER_ID,
	SMOKE_USER, "RsoSmokeUser", "viewer_unknown42", "another_chatter7", "json_chatter", "JsonChatter", "secretwords",
	"ircchatter9", "irc message text", "abcdefghijklmnopqrstuvwxyz0123", "zyxwvu9876543210zyxwvu98765432",
	"smkBearerTok123", "smkQuery55secret", "hunter2smoke", "smkAuthCode77", "smkState88", "q1w2e3r4t5y6u7i8o9p0a1s2d3f4g5",
	"SmokeWinUser", "smokelinuxuser", "smokemacuser", "eyJsmokeJwtPart1.eyJsmokeJwtPart2.sig3smoke",
	"SMOKE_DIAG_SETTINGS_MARKER", "SMOKE_DIAG_MEDIA_MARKER", "SMOKE_DIAG_CFG_MARKER", "smoke.mail@example.test",
	DIAG_CACHED_LOGIN, DIAG_CACHED_DISPLAY, DIAG_CACHED_ID_TEXT, "raiderperson8", "subperson4", "gifterperson6",
	"hashchan_six", "TagDisplay9", "55443322", "tagchatter", "tag message text", "raidlogin7", "RaidDisp7",
	"impertarget3", "impersonator3", "vettingmsgwords", "destructname5", "hashchannel5", "ShoutPerson2", "adduser8",
	"7766554433",
]
## attempts / refusals recorded by config_diagnostics, compared after Start.
var _diag_attempts_before_start: int = -1


## Polls `fake` every process frame until `cond` is true or `timeout_s` passes.
func _http_until(fake: FakeHttpServer, cond: Callable, timeout_s: float) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		fake.poll()
		if cond.call():
			return true
		await get_tree().process_frame
	fake.poll()
	return cond.call()


## The newest log: every kind of secret and name the sanitizer must remove.
func _diag_log_text() -> String:
	return "\n".join(PackedStringArray([
		"12 I[RSMain] Data folder: C:\\Users\\SmokeWinUser\\AppData\\Roaming\\Godot\\app_userdata\\Ridiculous Stream",
		"13 I[RSMain] Data folder: /home/smokelinuxuser/.local/share/godot/app_userdata/Ridiculous Stream",
		"14 I[RSMain] Data folder: /Users/smokemacuser/Library/Application Support/Godot",
		"15 I[RSNivekRelay] hello sent with " + DIAG_DEVICE_TOKEN + " (should never be logged)",
		"16 I[RSTwitcher] secret is " + DIAG_CLIENT_SECRET + " ok",
		"17 I[NoOBSWS] obs said " + DIAG_OBS_PASSWORD,
		"18 I[RSTwitcher] refresh " + DIAG_REFRESH_TOKEN,
		"19 I[RSTwitcher] Broadcaster set from the Twitch sign-in: " + DIAG_BROADCASTER,
		"20 I[TwitchChat] Listen to Chat of " + DIAG_BROADCASTER.to_lower() + " (" + DIAG_BROADCASTER_ID + ")",
		"21 I[RSTwitcher] Chat identity -> " + DIAG_BROADCASTER + " (" + DIAG_BROADCASTER_ID + ")",
		"22 I[RSCustom] Channel points redeemed. " + SMOKE_USER + " -> beans",
		"23 I[RSCustom] RsoSmokeUser says hi",
		"24 I[RSCustom] Power-up: 'jumpscare' (50 bits) from viewer_unknown42",
		"25 I[RSTwitcher] Follow received: channel.follow user=another_chatter7",
		"26 E[TwitchEventsub] Twitch send something undocumented: {\"user_login\": \"json_chatter\", \"user_name\": \"JsonChatter\", \"message\": {\"text\": \"hi there secretwords\"}}",
		"27 D[TwitchAPI] {\"access_token\": \"abcdefghijklmnopqrstuvwxyz0123\", \"expires_in\": 14400}",
		"28 D[IRC] > PASS oauth:zyxwvu9876543210zyxwvu98765432",
		"29 D[TwitchAPI] Authorization: Bearer smkBearerTok123",
		"30 D[TwitchAPI] POST https://id.twitch.tv/oauth2/token?client_secret=smkQuery55secret&grant_type=refresh_token",
		"31 W[NoOBSWS] password: hunter2smoke",
		"32 I[OAuth] redirect http://localhost:18297/?code=smkAuthCode77&state=smkState88",
		"33 I[RSTwitcher] stray q1w2e3r4t5y6u7i8o9p0a1s2d3f4g5 in a line",
		"34 D[IRC] :ircchatter9!ircchatter9@ircchatter9.tmi.twitch.tv PRIVMSG #" + DIAG_BROADCASTER.to_lower() + " :irc message text",
		"35 D[TwitchAPI] id_token eyJsmokeJwtPart1.eyJsmokeJwtPart2.sig3smoke",
		"36 I[RSTwitcher] contact smoke.mail@example.test",
		"37 " + DIAG_KEEP,
		# Known names that only verbatim replacement can catch (cached viewer).
		"38 I[RSCustom] seen " + DIAG_CACHED_DISPLAY + " / " + DIAG_CACHED_LOGIN + " (" + DIAG_CACHED_ID_TEXT + ") in chat",
		# Unknown usernames in follow / sub / raid alert lines.
		"39 I[RSEventAlerts] Raid alert: 12 viewers from raiderperson8",
		"40 I[RSEventAlerts] New sub by subperson4 (tier 1000)",
		"41 I[RSEventAlerts] Gift sub: channel.subscription.gift gifter_user_login=gifterperson6",
		# A channel as #name, IRC tags (display name differing from the login), raid USERNOTICE.
		"42 I[RSCustom] Joined channel #hashchan_six for chat",
		"43 D[IRC] @badge-info=;display-name=TagDisplay9;user-id=55443322;room-id=" + DIAG_BROADCASTER_ID \
			+ " :tagchatter!tagchatter@tagchatter.tmi.twitch.tv PRIVMSG #" + DIAG_BROADCASTER.to_lower() + " :tag message text",
		"44 D[IRC] @login=raidlogin7;msg-param-displayName=RaidDisp7;msg-id=raid :tmi.twitch.tv USERNOTICE #hashchan_six",
		# This app's and Twitcher's own lines that name someone.
		"45 W[RSVetting] Impersonate blocked (unknown broadcaster impertarget3). impersonator3: vettingmsgwords",
		"46 I[RSCustom] on_followed: destructibles_names(destructname5) called",
		"47 I[TwitchIrc] hashchannel5 joined",
		"48 RSShoutoutMng: ShoutPerson2 is not a streamer according to your list!",
		"49 E[RSUserMng] Adding user adduser8 with user_id 7766554433 error. User not found",
	])) + "\n"


## Writes the scratch log folder; returns its absolute path ("" on failure).
func _diag_stage_logs() -> String:
	var dir_abs := ProjectSettings.globalize_path(DIAG_LOG_DIR)
	if not _in_smoke_dir(dir_abs):
		return ""
	DirAccess.make_dir_recursive_absolute(dir_abs)
	_write_test_file(DIAG_LOG_DIR + "/godot.log", _diag_log_text())
	_write_test_file(DIAG_LOG_DIR + "/older.log", DIAG_OLDER_KEEP + " relay token " + DIAG_DEVICE_TOKEN + "\n")
	# Never read: not log files.
	_write_test_file(DIAG_LOG_DIR + "/settings.tres", "[gd_resource type=\"Resource\" script_class=\"RSSettings\" format=3]\nSMOKE_DIAG_SETTINGS_MARKER\n")
	_write_test_file(DIAG_LOG_DIR + "/clip.ogg", "SMOKE_DIAG_MEDIA_MARKER\n")
	_write_test_file(DIAG_LOG_DIR + "/notes.cfg", "SMOKE_DIAG_CFG_MARKER\n")
	return dir_abs


func _diag_cleanup_logs() -> bool:
	for f: String in ["godot.log", "older.log", "settings.tres", "clip.ogg", "notes.cfg"]:
		_remove_test_file(DIAG_LOG_DIR + "/" + f)
	DirAccess.remove_absolute(ProjectSettings.globalize_path(DIAG_LOG_DIR))
	return not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(DIAG_LOG_DIR))


## Puts the configured secrets and names in place (RS.settings, Twitcher's
## in-memory refresh token and a cached viewer in RSUserMng.unknown); returns
## what to restore.
func _diag_set_secrets() -> Dictionary:
	var s: RSSettings = RS.settings
	var saved := {
		"nivek_device_token": s.nivek_device_token, "client_secret": s.client_secret,
		"obs_websocket_password": s.obs_websocket_password, "broadcaster_name": s.broadcaster_name,
		"broadcaster_id": s.broadcaster_id,
	}
	s.nivek_device_token = DIAG_DEVICE_TOKEN
	s.client_secret = DIAG_CLIENT_SECRET
	s.obs_websocket_password = DIAG_OBS_PASSWORD
	s.broadcaster_name = DIAG_BROADCASTER
	s.broadcaster_id = DIAG_BROADCASTER_ID
	var token: Object = _diag_twitch_token()
	if token != null:
		saved["_refresh_token"] = token.get(&"_refresh_token")
		token.set(&"_refresh_token", DIAG_REFRESH_TOKEN)
	var cached := RSUser.new()
	cached.user_id = DIAG_CACHED_ID
	cached.username = DIAG_CACHED_LOGIN
	cached.display_name = DIAG_CACHED_DISPLAY
	RS.user_mng.unknown[DIAG_CACHED_ID] = cached
	return saved


func _diag_restore_secrets(saved: Dictionary) -> void:
	var s: RSSettings = RS.settings
	for k: String in ["nivek_device_token", "client_secret", "obs_websocket_password", "broadcaster_name", "broadcaster_id"]:
		s.set(k, saved[k])
	var token: Object = _diag_twitch_token()
	if token != null and saved.has("_refresh_token"):
		token.set(&"_refresh_token", saved["_refresh_token"])
	RS.user_mng.unknown.erase(DIAG_CACHED_ID)


func _diag_twitch_token() -> Object:
	var auth: Variant = RS.twitcher.get(&"auth")
	if not (auth is Object) or not is_instance_valid(auth):
		return null
	var token: Variant = (auth as Object).get(&"token")
	return token if token is Object and is_instance_valid(token) else null


## What is wrong with one recorded request (empty = fine): POST to the
## diagnostics path, JSON content type, the device token only as the Bearer
## header, the body schema, only log file names (no settings, media, cfg), the
## kept lines present and nothing in DIAG_FORBIDDEN anywhere in the body.
func _diag_request_problems(req: Dictionary, trigger: String) -> PackedStringArray:
	var bad := PackedStringArray()
	var headers: Dictionary = req.get("headers", {})
	var body: String = str(req.get("body", ""))
	if req.get("method", "") != "POST":
		bad.append("method %s" % req.get("method", ""))
	if req.get("path", "") != RSDiagnostics.DIAGNOSTICS_PATH:
		bad.append("path %s" % req.get("path", ""))
	if not str(headers.get("content-type", "")).begins_with("application/json"):
		bad.append("content-type %s" % headers.get("content-type", ""))
	if str(headers.get("authorization", "")) != "Bearer " + DIAG_DEVICE_TOKEN:
		bad.append("authorization header is not the device token as Bearer")
	if str(req.get("path", "")).contains(DIAG_DEVICE_TOKEN):
		bad.append("token in the URL")
	var parsed: Variant = JSON.parse_string(body)
	if not (parsed is Dictionary):
		bad.append("body is not a JSON object")
		return bad
	var d: Dictionary = parsed
	if int(d.get("schema", 0)) != RSDiagnostics.SCHEMA or str(d.get("trigger", "")) != trigger \
			or str(d.get("platform", "")) != OS.get_name() or str(d.get("engine", "")).is_empty() \
			or str(d.get("app_version", "")) != str(ProjectSettings.get_setting("application/config/version", "")) \
			or not str(d.get("sent_at", "")).ends_with("Z"):
		bad.append("fields schema=%s trigger=%s platform=%s engine=%s app_version=%s sent_at=%s" % [
			d.get("schema"), d.get("trigger"), d.get("platform"), d.get("engine"), d.get("app_version"), d.get("sent_at")])
	var want_keys := ["schema", "app_version", "platform", "engine", "sent_at", "trigger", "logs"]
	for k: Variant in d.keys():
		if not want_keys.has(str(k)):
			bad.append("unexpected key %s" % k)
	var logs: Variant = d.get("logs")
	var names: PackedStringArray = []
	var all_content := ""
	if logs is Array:
		for item: Variant in logs:
			if not (item is Dictionary) or (item as Dictionary).size() != 2:
				bad.append("log entry is not {name, content}")
				continue
			var nm: String = str((item as Dictionary).get("name", ""))
			names.append(nm)
			all_content += str((item as Dictionary).get("content", "")) + "\n"
			if nm.contains("/") or nm.contains("\\") or not RSDiagnostics.is_log_file_name(nm):
				bad.append("log name %s" % nm)
	else:
		bad.append("logs is not an array")
	names.sort()
	if names != PackedStringArray(["godot.log", "older.log"]):
		bad.append("log names %s, want godot.log and older.log only" % [names])
	if not all_content.contains(DIAG_KEEP) or not all_content.contains(DIAG_OLDER_KEEP):
		bad.append("kept lines missing (nothing useful sent)")
	var lower := body.to_lower()
	for f: String in DIAG_FORBIDDEN:
		if lower.contains(f.to_lower()):
			# Index only: the value itself is a test secret, still never printed.
			bad.append("forbidden value #%d in the body" % DIAG_FORBIDDEN.find(f))
	if body.length() > RSDiagnostics.MAX_TOTAL_CHARS + 4096:
		bad.append("body %d chars" % body.length())
	return bad


## config_diagnostics: the Advanced tab's Diagnostics rows (caption, toggle,
## note, button + status) sit below Toggle Debug View in that order, the toggle
## shows the default (off), the button is disabled and the status reads
## RSDiagnostics.STATUS_OFF, the tab fits, and nothing resizes the window.
## diagnostics_off_sends_nothing: with the toggle off, the button handler, the
## (disabled) button's pressed signal and RSDiagnostics.send_report itself all
## refuse: no request reaches the stub, no attempt is counted.
## diagnostics_manual_sanitized: toggle on (through the control, the setting
## follows), "Send diagnostics" sends one "manual" report to the stub ("Sent"
## in the status) whose body passes _diag_request_problems.
func _test_config_diagnostics() -> void:
	_begin()
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	var diag: RSDiagnostics = RS.diagnostics
	var bad: PackedStringArray = []
	var size0: Vector2i = wc.size
	var tab0: int = wc.current_tab_index()
	if diag == null:
		_report("config_diagnostics", false, "RS.diagnostics missing")
		return
	# --- layout and defaults ---
	var vb: VBoxContainer = wc.vb_advanced
	var btn_debug: Node = vb.get_node_or_null(^"btn_debug")
	var order: Array = [btn_debug, wc.lb_diagnostics_header, wc.ck_share_diagnostics, wc.lb_diagnostics_note, wc.hb_diagnostics]
	var last: int = -1
	for n: Variant in order:
		var idx: int = (n as Node).get_index() if n is Node and (n as Node).get_parent() == vb else -1
		if idx <= last:
			bad.append("order: %s at %d after %d" % [(n as Node).name if n is Node else "null", idx, last])
		last = idx
	if wc.btn_send_diagnostics == null or wc.btn_send_diagnostics.get_parent() != wc.hb_diagnostics \
			or wc.lb_diagnostics_status == null or wc.lb_diagnostics_status.get_parent() != wc.hb_diagnostics:
		bad.append("button / status not on one row")
	if wc.lb_diagnostics_header != null and (wc.lb_diagnostics_header.theme_type_variation != &"RSConfigHeader" \
			or wc.lb_diagnostics_header.text != RSWinConfig.DIAGNOSTICS_TITLE):
		bad.append("caption")
	if wc.lb_diagnostics_note != null and (wc.lb_diagnostics_note.text != RSWinConfig.DIAGNOSTICS_NOTE \
			or wc.lb_diagnostics_note.autowrap_mode == TextServer.AUTOWRAP_OFF \
			or wc.lb_diagnostics_note.theme_type_variation != &"RSConfigMuted"):
		bad.append("note")
	if RSSettings.new().share_diagnostics_enabled != false or s.share_diagnostics_enabled != false:
		bad.append("default not off")
	if wc.ck_share_diagnostics == null or wc.ck_share_diagnostics.button_pressed \
			or not wc.btn_send_diagnostics.disabled or wc.lb_diagnostics_status.text != RSDiagnostics.STATUS_OFF:
		bad.append("off state: toggle=%s button_disabled=%s status='%s'" % [
			wc.ck_share_diagnostics.button_pressed if wc.ck_share_diagnostics else null,
			wc.btn_send_diagnostics.disabled if wc.btn_send_diagnostics else null,
			wc.lb_diagnostics_status.text if wc.lb_diagnostics_status else ""])
	wc.select_tab(RSWinConfig.TAB_ADVANCED)
	await _physics_frames(2)
	await get_tree().process_frame
	var page := wc.tabs.get_tab_control(RSWinConfig.TAB_ADVANCED) as ScrollContainer
	if wc.tab_page_needed_height(RSWinConfig.TAB_ADVANCED) > page.size.y + 0.5 or page.get_v_scroll_bar().visible:
		bad.append("Advanced tab needs %.1f px, page %.1f" % [wc.tab_page_needed_height(RSWinConfig.TAB_ADVANCED), page.size.y])

	# --- off: nothing is sent ---
	var dir_abs := _diag_stage_logs()
	var fake := FakeHttpServer.new()
	var listening: bool = fake.listen()
	var endpoint0: String = diag.endpoint_override
	diag.endpoint_override = fake.url()
	diag.log_dirs_override = PackedStringArray([dir_abs]) if not dir_abs.is_empty() else PackedStringArray()
	var saved := _diag_set_secrets()
	var attempts0: int = diag.request_attempts
	var refused0: int = diag.refused_off
	var r1: bool = wc.send_diagnostics()
	wc.btn_send_diagnostics.pressed.emit()
	var r2: bool = diag.send_report(RSDiagnostics.TRIGGER_MANUAL)
	await _http_until(fake, func() -> bool: return not fake.requests.is_empty(), 0.5)
	var off_ok: bool = listening and not dir_abs.is_empty() and not r1 and not r2 and fake.requests.is_empty() \
		and diag.request_attempts == attempts0 and diag.refused_off == refused0 + 1 and not diag.is_busy() \
		and wc.lb_diagnostics_status.text == RSDiagnostics.STATUS_OFF and not s.share_diagnostics_enabled
	_report("diagnostics_off_sends_nothing", off_ok,
		"stub=%s logs_staged=%s handler=%s direct=%s requests=%d attempts +%d refused +%d status='%s'" % [
		listening, not dir_abs.is_empty(), r1, r2, fake.requests.size(), diag.request_attempts - attempts0,
		diag.refused_off - refused0, wc.lb_diagnostics_status.text])

	# --- on: one sanitized manual report ---
	_begin()
	wc.ck_share_diagnostics.button_pressed = true
	var on_state: bool = s.share_diagnostics_enabled and not wc.btn_send_diagnostics.disabled \
		and wc.lb_diagnostics_status.text != RSDiagnostics.STATUS_OFF
	wc.btn_send_diagnostics.pressed.emit()
	var sending: bool = diag.is_busy() and wc.lb_diagnostics_status.text == RSDiagnostics.STATUS_SENDING \
		and wc.btn_send_diagnostics.disabled
	var arrived: bool = await _http_until(fake, func() -> bool: return fake.requests.size() >= 1 and not diag.is_busy(), 8.0)
	var problems := PackedStringArray()
	if fake.requests.size() == 1:
		problems = _diag_request_problems(fake.requests[0], RSDiagnostics.TRIGGER_MANUAL)
	var sent_ok: bool = arrived and fake.requests.size() == 1 and diag.status_text == RSDiagnostics.STATUS_SENT \
		and wc.lb_diagnostics_status.text == RSDiagnostics.STATUS_SENT and not wc.btn_send_diagnostics.disabled \
		and diag.request_attempts == attempts0 + 1 and diag.last_trigger == RSDiagnostics.TRIGGER_MANUAL
	var twitch_token_checked: bool = saved.has("_refresh_token")
	# Restore: toggle off through the control, secrets back, folder gone.
	wc.ck_share_diagnostics.button_pressed = false
	var off_again: bool = not s.share_diagnostics_enabled and wc.btn_send_diagnostics.disabled \
		and wc.lb_diagnostics_status.text == RSDiagnostics.STATUS_OFF
	_diag_restore_secrets(saved)
	diag.endpoint_override = endpoint0
	diag.log_dirs_override = PackedStringArray()
	fake.stop()
	var cleaned: bool = _diag_cleanup_logs()
	# Unconditional: a debounced save may already have written the test values.
	RS.save_settings()
	_diag_attempts_before_start = diag.request_attempts
	_report("diagnostics_manual_sanitized", on_state and sending and sent_ok and problems.is_empty() and off_again and cleaned,
		"toggle_on_enables_button=%s sending=%s sent=%s(requests=%d status='%s') problems=%s twitch_token_checked=%s toggle_off_again=%s cleaned=%s" % [
		on_state, sending, sent_ok, fake.requests.size(), diag.status_text, problems, twitch_token_checked, off_again, cleaned])

	wc.select_tab(tab0)
	await _physics_frames(2)
	if wc.size != size0:
		bad.append("window %s -> %s" % [size0, wc.size])
	_report("config_diagnostics", bad.is_empty(), "size=%s problems=%s" % [wc.size, bad])


## diagnostics_startup_off: "Save & Start Overlay" ran the startup hook once
## (RSMain._start_sources -> send_startup_report) with Share diagnostics off
## (the default): nothing sent, no attempt since config_diagnostics.
## diagnostics_startup_on: with the toggle on, the startup report goes out once
## (trigger "startup", body passes _diag_request_problems); a second call in the
## same session sends nothing more.
func _test_diagnostics_startup() -> void:
	_begin()
	var diag: RSDiagnostics = RS.diagnostics
	var s: RSSettings = RS.settings
	var off_ok: bool = RS.overlay_active and diag.startup_runs == 1 and not diag.startup_sent \
		and diag.request_attempts == _diag_attempts_before_start and not s.share_diagnostics_enabled
	_report("diagnostics_startup_off", off_ok, "overlay_active=%s startup_runs=%d startup_sent=%s attempts=%d (before Start %d) toggle=%s" % [
		RS.overlay_active, diag.startup_runs, diag.startup_sent, diag.request_attempts, _diag_attempts_before_start,
		s.share_diagnostics_enabled])

	_begin()
	var dir_abs := _diag_stage_logs()
	var fake := FakeHttpServer.new()
	var listening: bool = fake.listen()
	var endpoint0: String = diag.endpoint_override
	diag.endpoint_override = fake.url()
	diag.log_dirs_override = PackedStringArray([dir_abs]) if not dir_abs.is_empty() else PackedStringArray()
	var saved := _diag_set_secrets()
	s.share_diagnostics_enabled = true
	diag._startup_done = false
	diag.startup_sent = false
	diag.send_startup_report()
	var arrived: bool = await _http_until(fake, func() -> bool: return fake.requests.size() >= 1 and not diag.is_busy(), 8.0)
	var problems := PackedStringArray()
	if fake.requests.size() == 1:
		problems = _diag_request_problems(fake.requests[0], RSDiagnostics.TRIGGER_STARTUP)
	var sent_ok: bool = arrived and diag.startup_sent and diag.status_text == RSDiagnostics.STATUS_SENT
	diag.send_startup_report()
	await _http_until(fake, func() -> bool: return fake.requests.size() > 1, 0.5)
	var once: bool = fake.requests.size() == 1
	s.share_diagnostics_enabled = false
	# The setting was flipped directly (not through the control) and the
	# report_finished refresh pressed ck_share_diagnostics; sync it back so
	# later checks start from an unpressed toggle.
	if RS.win_config != null:
		RS.win_config.refresh_diagnostics_controls()
	_diag_restore_secrets(saved)
	diag.endpoint_override = endpoint0
	diag.log_dirs_override = PackedStringArray()
	fake.stop()
	var cleaned: bool = _diag_cleanup_logs()
	_report("diagnostics_startup_on", listening and sent_ok and problems.is_empty() and once and cleaned,
		"stub=%s sent=%s(status '%s') problems=%s once_per_session=%s(requests=%d) cleaned=%s" % [
		listening, sent_ok, diag.status_text, problems, once, fake.requests.size(), cleaned])


## diagnostics_no_token: Share diagnostics on but no device token configured
## (the settings field blank; the smoke run unsets NIVEK_DEVICE_TOKEN and pins
## nivek_relay.env empty). The endpoint needs the token, so: the Send
## diagnostics button is disabled and the status reads
## RSDiagnostics.STATUS_NO_TOKEN (on one clipped line); the button handler,
## the button's pressed signal, send_report and the startup report all refuse,
## no request reaches the loopback stub and no attempt is counted. With the
## toggle off again STATUS_OFF wins; a token in settings re-enables the button
## and clears the message. The window is never resized.
func _test_diagnostics_no_token() -> void:
	_begin()
	const NAME := "diagnostics_no_token"
	var wc: RSWinConfig = RS.win_config
	var s: RSSettings = RS.settings
	var diag: RSDiagnostics = RS.diagnostics
	var bad: PackedStringArray = []
	var size0: Vector2i = wc.size
	var dir_abs := _diag_stage_logs()
	var fake := FakeHttpServer.new()
	var listening: bool = fake.listen()
	var endpoint0: String = diag.endpoint_override
	diag.endpoint_override = fake.url()
	diag.log_dirs_override = PackedStringArray([dir_abs]) if not dir_abs.is_empty() else PackedStringArray()
	var token0: String = s.nivek_device_token
	s.nivek_device_token = ""
	if not listening or dir_abs.is_empty():
		bad.append("stub=%s logs_staged=%s" % [listening, not dir_abs.is_empty()])
	if diag.has_device_token():
		bad.append("a device token is still configured (environment or nivek_relay.env)")
	var attempts0: int = diag.request_attempts
	var no_token0: int = diag.refused_no_token
	var off0: int = diag.refused_off

	# Start from a known state: setting off and the control synced to it, so
	# pressing the toggle below really emits toggled (a still-pressed control
	# would emit nothing and leave the setting off).
	if s.share_diagnostics_enabled:
		wc.ck_share_diagnostics.button_pressed = false
	s.share_diagnostics_enabled = false
	wc.refresh_diagnostics_controls()
	if wc.ck_share_diagnostics.button_pressed:
		bad.append("toggle still pressed with the setting off")
	# Toggle on through the control: button disabled, pairing message shown.
	wc.ck_share_diagnostics.button_pressed = true
	if not s.share_diagnostics_enabled or not wc.btn_send_diagnostics.disabled \
			or wc.lb_diagnostics_status.text != RSDiagnostics.STATUS_NO_TOKEN:
		bad.append("on without token: toggle=%s button_disabled=%s status='%s'" % [
			s.share_diagnostics_enabled, wc.btn_send_diagnostics.disabled, wc.lb_diagnostics_status.text])
	if not wc.lb_diagnostics_status.clip_text or wc.lb_diagnostics_status.autowrap_mode != TextServer.AUTOWRAP_OFF:
		bad.append("status label no longer clips on one line")
	# The button (handler and signal), a direct call and the startup report.
	var r1: bool = wc.send_diagnostics()
	wc.btn_send_diagnostics.pressed.emit()
	var r2: bool = diag.send_report(RSDiagnostics.TRIGGER_MANUAL)
	var startup_done0: bool = diag._startup_done
	var startup_sent0: bool = diag.startup_sent
	diag._startup_done = false
	diag.startup_sent = false
	diag.send_startup_report()
	var startup_sent: bool = diag.startup_sent
	diag._startup_done = startup_done0
	diag.startup_sent = startup_sent0
	await _http_until(fake, func() -> bool: return not fake.requests.is_empty(), 0.5)
	if r1 or r2 or startup_sent:
		bad.append("reported started: handler=%s direct=%s startup=%s" % [r1, r2, startup_sent])
	if not fake.requests.is_empty() or diag.request_attempts != attempts0 or diag.is_busy():
		bad.append("sent: requests=%d attempts +%d busy=%s" % [fake.requests.size(), diag.request_attempts - attempts0, diag.is_busy()])
	if diag.refused_no_token != no_token0 + 4:
		bad.append("refused_no_token +%d, want +4" % (diag.refused_no_token - no_token0))
	if diag.status_text != RSDiagnostics.STATUS_NO_TOKEN or wc.lb_diagnostics_status.text != RSDiagnostics.STATUS_NO_TOKEN \
			or not wc.btn_send_diagnostics.disabled:
		bad.append("after refusals: status='%s' label='%s' button_disabled=%s" % [
			diag.status_text, wc.lb_diagnostics_status.text, wc.btn_send_diagnostics.disabled])

	# Off wins: toggle off (still no token) shows STATUS_OFF and refuses as off.
	wc.ck_share_diagnostics.button_pressed = false
	var r3: bool = diag.send_report(RSDiagnostics.TRIGGER_MANUAL)
	if r3 or wc.lb_diagnostics_status.text != RSDiagnostics.STATUS_OFF or diag.status_text != RSDiagnostics.STATUS_OFF \
			or diag.refused_off != off0 + 1 or diag.refused_no_token != no_token0 + 4:
		bad.append("off with no token: label='%s' status='%s' refused_off +%d refused_no_token +%d" % [
			wc.lb_diagnostics_status.text, diag.status_text, diag.refused_off - off0, diag.refused_no_token - no_token0])

	# Paired again (settings token; the relay is not restarted here): the
	# button is enabled and the message is gone. Nothing is pressed.
	wc.ck_share_diagnostics.button_pressed = true
	s.nivek_device_token = DIAG_DEVICE_TOKEN
	wc.refresh_diagnostics_controls()
	if wc.btn_send_diagnostics.disabled or wc.lb_diagnostics_status.text == RSDiagnostics.STATUS_NO_TOKEN \
			or wc.lb_diagnostics_status.text == RSDiagnostics.STATUS_OFF:
		bad.append("paired: button_disabled=%s label='%s'" % [wc.btn_send_diagnostics.disabled, wc.lb_diagnostics_status.text])

	# Restore.
	wc.ck_share_diagnostics.button_pressed = false
	s.nivek_device_token = token0
	wc.refresh_diagnostics_controls()
	await _http_until(fake, func() -> bool: return not fake.requests.is_empty(), 0.2)
	if not fake.requests.is_empty() or diag.request_attempts != attempts0:
		bad.append("a request reached the stub (%d)" % fake.requests.size())
	diag.endpoint_override = endpoint0
	diag.log_dirs_override = PackedStringArray()
	fake.stop()
	if not _diag_cleanup_logs():
		bad.append("scratch logs not removed")
	# Unconditional: a debounced save may already have written the test values.
	RS.save_settings()
	if wc.size != size0:
		bad.append("window %s -> %s" % [size0, wc.size])
	_report(NAME, bad.is_empty(), "problems=%s" % [bad])


## Points RS.diagnostics at a fresh loopback stub with the scratch logs and the
## test secrets, Share diagnostics on (the setting only; the control is synced
## back by _diag_session_end). Returns the state _diag_session_end restores, or
## {} when the stub or the logs could not be set up.
func _diag_session_begin(log_dir_abs: String) -> Dictionary:
	var diag: RSDiagnostics = RS.diagnostics
	var fake := FakeHttpServer.new()
	if not fake.listen() or log_dir_abs.is_empty():
		fake.stop()
		return {}
	var st := {"fake": fake, "endpoint0": diag.endpoint_override, "saved": _diag_set_secrets(),
		"toggle0": RS.settings.share_diagnostics_enabled}
	diag.endpoint_override = fake.url()
	diag.log_dirs_override = PackedStringArray([log_dir_abs])
	RS.settings.share_diagnostics_enabled = true
	return st


func _diag_session_end(st: Dictionary) -> void:
	var diag: RSDiagnostics = RS.diagnostics
	RS.settings.share_diagnostics_enabled = st["toggle0"]
	if RS.win_config != null:
		RS.win_config.refresh_diagnostics_controls()
	_diag_restore_secrets(st["saved"])
	diag.endpoint_override = st["endpoint0"]
	diag.log_dirs_override = PackedStringArray()
	diag.extra_names = PackedStringArray()
	(st["fake"] as FakeHttpServer).stop()
	# Unconditional: a debounced save may already have written the test values.
	RS.save_settings()


## diagnostics_word_names: the CI leak, end to end. Known names that are words
## of the sanitizer's own patterns ("home" as a HOME folder named "home" once
## added on CI, "secret", "users", "media", "token") are collected
## (RSDiagnostics.extra_names) and a manual report is sent to the loopback
## stub: the body passes _diag_request_problems (no smokelinuxuser from
## "/home/smokelinuxuser/...", no client_secret value, ...).
func _test_diagnostics_word_names() -> void:
	_begin()
	const NAME := "diagnostics_word_names"
	var diag: RSDiagnostics = RS.diagnostics
	var st := _diag_session_begin(_diag_stage_logs())
	if st.is_empty():
		_diag_cleanup_logs()
		_report(NAME, false, "stub or scratch logs not set up")
		return
	var fake: FakeHttpServer = st["fake"]
	diag.extra_names = PackedStringArray(["home", "secret", "users", "media", "token"])
	var collected: PackedStringArray = diag.collect_names()
	var has_home: bool = collected.has("home") and collected.has("secret")
	var started: bool = diag.send_report(RSDiagnostics.TRIGGER_MANUAL)
	var arrived: bool = await _http_until(fake, func() -> bool: return fake.requests.size() >= 1 and not diag.is_busy(), 8.0)
	var problems := PackedStringArray()
	var linux_user_gone := false
	if fake.requests.size() == 1:
		problems = _diag_request_problems(fake.requests[0], RSDiagnostics.TRIGGER_MANUAL)
		linux_user_gone = not str(fake.requests[0].get("body", "")).to_lower().contains("smokelinuxuser")
	var sent: bool = started and arrived and fake.requests.size() == 1 and diag.status_text == RSDiagnostics.STATUS_SENT
	_diag_session_end(st)
	var cleaned: bool = _diag_cleanup_logs()
	_report(NAME, has_home and sent and linux_user_gone and problems.is_empty() and cleaned,
		"names_collected=%s sent=%s(requests=%d status '%s') home_folder_user_removed=%s problems=%s cleaned=%s" % [
		has_home, sent, fake.requests.size(), diag.status_text, linux_user_gone, problems, cleaned])


## diagnostics_no_logs: toggle on and paired, but the log folder holds no log
## file, then only a blank one (whitespace, plus a settings.tres that is never
## read): send_report refuses, the status reads "No log files to send", the
## stub gets nothing and no attempt is counted (nivek would answer 400 to an
## empty "logs").
func _test_diagnostics_no_logs() -> void:
	_begin()
	const NAME := "diagnostics_no_logs"
	const EMPTY_DIR := "user://smoke_diag_empty_logs"
	var diag: RSDiagnostics = RS.diagnostics
	var bad: PackedStringArray = []
	var dir_abs := ProjectSettings.globalize_path(EMPTY_DIR)
	if not _in_smoke_dir(dir_abs):
		_report(NAME, false, "scratch folder not in the smoke data dir")
		return
	DirAccess.make_dir_recursive_absolute(dir_abs)
	var st := _diag_session_begin(dir_abs)
	if st.is_empty():
		DirAccess.remove_absolute(dir_abs)
		_report(NAME, false, "stub not listening")
		return
	var fake: FakeHttpServer = st["fake"]
	var attempts0: int = diag.request_attempts
	var r_none: bool = diag.send_report(RSDiagnostics.TRIGGER_MANUAL)
	var status_none: String = diag.status_text
	_write_test_file(EMPTY_DIR + "/godot.log", "  \n\n\t\n")
	_write_test_file(EMPTY_DIR + "/settings.tres", "SMOKE_DIAG_SETTINGS_MARKER\n")
	var r_blank: bool = diag.send_report(RSDiagnostics.TRIGGER_MANUAL)
	var status_blank: String = diag.status_text
	var payload_logs: int = (diag.build_payload(RSDiagnostics.TRIGGER_MANUAL)["logs"] as Array).size()
	await _http_until(fake, func() -> bool: return not fake.requests.is_empty(), 0.5)
	if r_none or status_none != RSDiagnostics.STATUS_NO_LOGS:
		bad.append("no files: started=%s status='%s'" % [r_none, status_none])
	if r_blank or status_blank != RSDiagnostics.STATUS_NO_LOGS or payload_logs != 0:
		bad.append("blank file: started=%s status='%s' logs=%d" % [r_blank, status_blank, payload_logs])
	if not fake.requests.is_empty() or diag.request_attempts != attempts0 or diag.is_busy():
		bad.append("sent: requests=%d attempts +%d busy=%s" % [fake.requests.size(), diag.request_attempts - attempts0, diag.is_busy()])
	if RS.win_config != null and RS.win_config.lb_diagnostics_status.text != RSDiagnostics.STATUS_NO_LOGS:
		bad.append("config status '%s'" % RS.win_config.lb_diagnostics_status.text)
	_diag_session_end(st)
	_remove_test_file(EMPTY_DIR + "/godot.log")
	_remove_test_file(EMPTY_DIR + "/settings.tres")
	DirAccess.remove_absolute(dir_abs)
	if DirAccess.dir_exists_absolute(dir_abs):
		bad.append("scratch folder not removed")
	_report(NAME, bad.is_empty(), "problems=%s" % [bad])


## diagnostics_http_status: the loopback stub answers each report with an
## error: 401 -> "Device token rejected, pair again", 413 -> "Report too
## large", 429 with Retry-After: 90 -> "Try again in 2 min", 429 without it ->
## the generic retry message, 500 -> "Failed: HTTP 500"; the config window's
## status shows the same. Plus http_failure_text on fixed headers (Retry-After
## any case, rounded up, at least 1 min; an HTTP date -> generic).
func _test_diagnostics_http_status() -> void:
	_begin()
	const NAME := "diagnostics_http_status"
	var diag: RSDiagnostics = RS.diagnostics
	var bad: PackedStringArray = []
	var st := _diag_session_begin(_diag_stage_logs())
	if st.is_empty():
		_diag_cleanup_logs()
		_report(NAME, false, "stub or scratch logs not set up")
		return
	var fake: FakeHttpServer = st["fake"]
	var cases: Array = [
		[401, "", RSDiagnostics.STATUS_TOKEN_REJECTED],
		[413, "", RSDiagnostics.STATUS_TOO_LARGE],
		[429, "Retry-After: 90\r\n", "Try again in 2 min"],
		[429, "", RSDiagnostics.STATUS_RETRY_LATER],
		[500, "", "Failed: HTTP 500"],
	]
	for i: int in cases.size():
		var c: Array = cases[i]
		fake.status_code = c[0]
		fake.extra_headers = c[1]
		var started: bool = diag.send_report(RSDiagnostics.TRIGGER_MANUAL)
		var arrived: bool = await _http_until(fake, func() -> bool: return fake.requests.size() >= i + 1 and not diag.is_busy(), 8.0)
		var label: String = RS.win_config.lb_diagnostics_status.text if RS.win_config != null else str(c[2])
		if not started or not arrived or diag.status_text != c[2] or label != c[2]:
			bad.append("%d%s: started=%s arrived=%s status='%s' label='%s'" % [
				c[0], " (Retry-After)" if not str(c[1]).is_empty() else "", started, arrived, diag.status_text, label])
	var unit := {
		"a": [429, PackedStringArray(["retry-after: 120"]), "Try again in 2 min"],
		"b": [429, PackedStringArray(["Content-Type: application/json", "Retry-After: 1"]), "Try again in 1 min"],
		"c": [429, PackedStringArray(["Retry-After: 0"]), "Try again in 1 min"],
		"d": [429, PackedStringArray(["Retry-After: Wed, 21 Oct 2026 07:28:00 GMT"]), RSDiagnostics.STATUS_RETRY_LATER],
		"e": [401, PackedStringArray(), RSDiagnostics.STATUS_TOKEN_REJECTED],
		"f": [404, PackedStringArray(), "Failed: HTTP 404"],
	}
	for k: String in unit:
		var u: Array = unit[k]
		var got: String = RSDiagnostics.http_failure_text(u[0], u[1])
		if got != u[2]:
			bad.append("http_failure_text %s: '%s' (want '%s')" % [k, got, u[2]])
	_diag_session_end(st)
	if not _diag_cleanup_logs():
		bad.append("scratch logs not removed")
	_report(NAME, bad.is_empty(), "requests=%d problems=%s" % [fake.requests.size(), bad])


## diagnostics_endpoint: RSDiagnostics.endpoint_from_relay_url (wss -> https,
## ws -> http, same host and port, path /api/overlay/diagnostics, no query or
## user info, blank -> the default, other schemes -> none), and endpoint_url()
## on the live node: from RS.settings.nivek_relay_url, overridden by
## NIVEK_DIAGNOSTICS_URL. Computed only: nothing is sent.
func _test_diagnostics_endpoint() -> void:
	_begin()
	var cases := {
		"wss://peanutbudderbot.com/api/overlay/connect": "https://peanutbudderbot.com/api/overlay/diagnostics",
		"ws://127.0.0.1:8787/api/overlay/connect": "http://127.0.0.1:8787/api/overlay/diagnostics",
		"WSS://Relay.Example.test:4443/x/y?token=abc#frag": "https://Relay.Example.test:4443/api/overlay/diagnostics",
		"https://relay.example.test/foo": "https://relay.example.test/api/overlay/diagnostics",
		"http://relay.example.test:8080": "http://relay.example.test:8080/api/overlay/diagnostics",
		"wss://user:pw@relay.example.test/api/overlay/connect": "https://relay.example.test/api/overlay/diagnostics",
		"relay.example.test/api/overlay/connect": "https://relay.example.test/api/overlay/diagnostics",
		"  wss://peanutbudderbot.com/api/overlay/connect  ": "https://peanutbudderbot.com/api/overlay/diagnostics",
		"": RSDiagnostics.DEFAULT_ENDPOINT,
		"ftp://relay.example.test/x": "",
		"wss://": "",
		"wss:///api/overlay/connect": "",
	}
	var bad: PackedStringArray = []
	for k: String in cases:
		var got: String = RSDiagnostics.endpoint_from_relay_url(k)
		if got != cases[k]:
			bad.append("'%s' -> '%s' (want '%s')" % [k, got, cases[k]])
	if RSDiagnostics.DEFAULT_ENDPOINT != "https://peanutbudderbot.com/api/overlay/diagnostics":
		bad.append("default endpoint")
	if RSDiagnostics.endpoint_from_relay_url(RSSettings.new().nivek_relay_url) != RSDiagnostics.DEFAULT_ENDPOINT:
		bad.append("default relay url does not give the default endpoint")
	var diag: RSDiagnostics = RS.diagnostics
	var s: RSSettings = RS.settings
	var endpoint0: String = diag.endpoint_override
	var url0: String = s.nivek_relay_url
	diag.endpoint_override = ""
	s.nivek_relay_url = "ws://relay.example.test:8787/api/overlay/connect"
	var from_settings: String = diag.endpoint_url()
	OS.set_environment(RSDiagnostics.ENV_URL, "http://127.0.0.1:9/env-override")
	var from_env: String = diag.endpoint_url()
	OS.unset_environment(RSDiagnostics.ENV_URL)
	var after_env: String = diag.endpoint_url()
	s.nivek_relay_url = url0
	diag.endpoint_override = endpoint0
	if from_settings != "http://relay.example.test:8787/api/overlay/diagnostics":
		bad.append("from settings '%s'" % from_settings)
	if from_env != "http://127.0.0.1:9/env-override" or after_env != from_settings:
		bad.append("env override '%s' / after '%s'" % [from_env, after_env])
	_report("diagnostics_endpoint", bad.is_empty() and diag.request_attempts == _diag_attempts_before_start,
		"cases=%d problems=%s" % [cases.size(), bad])


## diagnostics_sanitize: RSDiagnostics.sanitize on fixed text with explicit
## secrets and names: configured values (any case), JSON / key=value / header /
## IRC / URL secrets, long token-like runs, chatter names in this app's log
## lines and alert lines (follow / raid, localized display names), a display
## name differing from the login, #channel names, IRC tag names, home folder
## user names are all gone; ordinary text (error codes, numbers, messages,
## user:// paths, colour codes) stays.
func _test_diagnostics_sanitize() -> void:
	_begin()
	var secrets := PackedStringArray(["cfgSecretAbc", "smoke-client-id-xyz", "pw!"])
	var names := PackedStringArray(["StreamerPerson", "chattyviewer", "ChattyDisplayX"])
	var text := "\n".join(PackedStringArray([
		"token CFGSECRETABC and smoke-client-id-xyz",
		"broadcaster streamerperson went live; Chattyviewer said hi",
		"{\"refresh_token\": \"r3fr3shT0k3nValue\", \"display_name\": \"SomeDisplay\", \"code\": 4003}",
		"client_secret=abcSecret99 device_token: devTok77 api_key='k3yK3y'",
		"Authorization: OAuth oauthTok55",
		"< PASS oauth:ircTok123",
		"wss://bob:hunter2@relay.example.test/api/overlay/connect",
		"Power-up '%s' from bitsgiver9: duplicate id" % "jumpscare",
		"C:\\\\Users\\\\WinPerson\\\\AppData and C:/Users/WinPerson2/x and /home/linuxperson/x",
		"raw 0123456789abcdef0123456789abcdef here",
		"\u001b[1mbold\u001b[0m KEEP_ME error 4003 volume 80",
		# Display name differing from the login (both known), a localized
		# display name, a #channel, alert lines, IRC tags.
		"ChattyDisplayX cheered 100",
		"Cheer: 100 bits from \u5c0f\u660e\u3061\u3083\u3093 (anon=false)",
		"Joined #chanform_q now; log at user://logs/godot.log [color=#00ff00]ok[/color]",
		"Follow alert: followed by followerz5",
		"Raid alert: 3 viewers from raidfriend4",
		"@badge-info=;display-name=IrcDisp2;login=irclogin2;user-id=4455667 :tmi.twitch.tv USERNOTICE #chanform_q",
	]))
	var out: String = RSDiagnostics.sanitize(text, secrets, names)
	var gone := ["cfgsecretabc", "smoke-client-id-xyz", "streamerperson", "chattyviewer", "r3fr3sht0k3nvalue", "somedisplay",
		"abcsecret99", "devtok77", "k3yk3y", "oauthtok55", "irctok123", "hunter2", "bob:", "bitsgiver9", "winperson",
		"winperson2", "linuxperson", "0123456789abcdef0123456789abcdef", "\u001b[", "chattydisplayx",
		"\u5c0f\u660e\u3061\u3083\u3093", "chanform_q", "followerz5", "raidfriend4", "ircdisp2", "irclogin2", "4455667"]
	var bad: PackedStringArray = []
	var lower := out.to_lower()
	for g: String in gone:
		if lower.contains(g):
			bad.append("still has #%d" % gone.find(g))
	for keep: String in ["KEEP_ME error 4003 volume 80", "4003", "relay.example.test/api/overlay/connect", "bold",
			"user://logs/godot.log", "[color=#00ff00]"]:
		if not out.contains(keep):
			bad.append("lost '%s'" % keep)
	# A 3-character secret (MIN_REPLACE_LEN) is still replaced verbatim.
	if RSDiagnostics.sanitize("a pw! b", PackedStringArray(["pw!"])).contains("pw!"):
		bad.append("3-char secret kept")
	if RSDiagnostics.sanitize("") != "":
		bad.append("empty text")
	# Known names that are words of the patterns themselves ("home", "secret",
	# "Users", "media", "token"): the patterns run first, so the home-folder
	# user names and the client_secret values are still removed, and the names
	# then go as whole words only (not inside "homework" or "client_secret").
	var word_names := PackedStringArray(["home", "secret", "Users", "media", "token"])
	var wtext := "\n".join(PackedStringArray([
		"Data folder: /home/smokelinuxuser/.local/share/godot",
		"Data folder: C:\\Users\\WinWordUser\\AppData",
		"mounted /media/mediaperson/disk",
		"POST https://id.twitch.tv/oauth2/token?client_secret=wordSecret42&grant_type=refresh_token",
		"client_secret=wordSecret43 next",
		"secret home media token stay home",
		"keep homework secretly tokens",
	]))
	var wout: String = RSDiagnostics.sanitize(wtext, PackedStringArray(), word_names)
	var wlower := wout.to_lower()
	for g: String in ["smokelinuxuser", "winworduser", "mediaperson", "wordsecret42", "wordsecret43"]:
		if wlower.contains(g):
			bad.append("word names: still has '%s'" % g)
	for keep: String in ["client_secret=" + RSDiagnostics.REDACTED + " next", "keep homework secretly tokens",
			"<user> <user> <user> <user> stay <user>", "/<user>/<user>/.local/share/godot"]:
		if not wout.contains(keep):
			bad.append("word names: missing '%s'" % keep)
	# Placeholders survive names "user" / "redacted"; an "<id>_<login>" word
	# (users folder file) goes when a part is known; a longer word containing
	# a name stays; a name with punctuation is bounded where it has word ends.
	var ph: String = RSDiagnostics.replace_names("a <user> b <redacted> user", PackedStringArray(["user", "redacted"]))
	if ph != "a <user> b <redacted> <user>":
		bad.append("placeholders: '%s'" % ph)
	var comp: String = RSDiagnostics.replace_names("users/778899001_cachedlogin_k.json", PackedStringArray(["cachedlogin_k"]))
	if comp != "users/<user>.json":
		bad.append("id_login file: '%s'" % comp)
	var whole: String = RSDiagnostics.replace_names("chattyviewer2 Chattyviewer", PackedStringArray(["chattyviewer"]))
	if whole != "chattyviewer2 <user>":
		bad.append("whole words: '%s'" % whole)
	var dotted: String = RSDiagnostics.replace_names("by first.last and xfirst.lastx and First.Last.", PackedStringArray(["first.last"]))
	if dotted != "by <user> and xfirst.lastx and <user>.":
		bad.append("punctuated name: '%s'" % dotted)
	# The OS account names: a HOME folder only counts when it is the account
	# name (CI: HOME=.../home, USER=runner gives no "home").
	var ci_names: PackedStringArray = RSDiagnostics.account_names({"HOME": "/home/runner/work/_temp/rso/home", "USER": "runner"})
	if ci_names != PackedStringArray(["runner"]):
		bad.append("account names (CI) %s" % [ci_names])
	var win_names: PackedStringArray = RSDiagnostics.account_names({"USERPROFILE": "C:\\Users\\Kev", "USERNAME": "kev"})
	if not win_names.has("Kev") or not win_names.has("kev"):
		bad.append("account names (Windows) %s" % [win_names])
	_report("diagnostics_sanitize", bad.is_empty(), "problems=%s" % [bad])


## diagnostics_name_boundaries: a known pure-ASCII name next to a non-ASCII
## character (emoji, curly apostrophe, "…", CJK text, before or after it, any
## case) is still replaced, in RSDiagnostics.replace_names and sanitize; the
## name inside a longer ASCII word ("kevins", "xkevin", "kevin_x") stays; a
## non-ASCII display name and a punctuated ASCII name next to an emoji still go.
func _test_diagnostics_name_boundaries() -> void:
	_begin()
	var wave: String = char(0x1F44B)
	var apos := "’"
	var ellipsis := "…"
	var san := "さん"
	var cjk_name := "小明ちゃん"
	var names := PackedStringArray(["kevin", cjk_name, "first.last"])
	var bad: PackedStringArray = []
	var cases: Array = [
		["kevin" + wave, "<user>" + wave],
		[wave + "kevin", wave + "<user>"],
		["Kevin" + apos + "s stream", "<user>" + apos + "s stream"],
		[apos + "KEVIN" + apos, apos + "<user>" + apos],
		["kevin" + ellipsis, "<user>" + ellipsis],
		[ellipsis + "kevin", ellipsis + "<user>"],
		["kevin" + san, "<user>" + san],
		[san + "kevin", san + "<user>"],
		["users/778899001_kevin" + ellipsis, "users/<user>" + ellipsis],
		["first.last" + wave, "<user>" + wave],
		["kevins xkevin kevin_x kevin2", "kevins xkevin kevin_x kevin2"],
		["hi " + cjk_name + "!", "hi <user>!"],
	]
	for c: Array in cases:
		var got: String = RSDiagnostics.replace_names(c[0], names)
		if got != c[1]:
			bad.append("case #%d: '%s'" % [cases.find(c), got])
	var out: String = RSDiagnostics.sanitize("hello kevin" + wave + " and kevin" + apos + "s pal kevins", PackedStringArray(), names)
	if out != "hello <user>" + wave + " and <user>" + apos + "s pal kevins":
		bad.append("sanitize: '%s'" % out)
	_report("diagnostics_name_boundaries", bad.is_empty(), "cases=%d problems=%s" % [cases.size(), bad])


## settings_share_diagnostics_default: RSSettings.share_diagnostics_enabled is
## false by default; a settings.tres from before the key loads it false and
## keeps its other values, nothing migrated, and a save keeps them without
## writing the key (default values are not stored).
func _test_settings_share_diagnostics_default() -> void:
	_begin()
	const NAME := "settings_share_diagnostics_default"
	var path := ProjectSettings.globalize_path("user://smoke_share_diagnostics_default.tres")
	var resaved_path := ProjectSettings.globalize_path("user://smoke_share_diagnostics_default_resaved.tres")
	if not (_in_smoke_dir(path) and _in_smoke_dir(resaved_path)):
		_report(NAME, false, "temp path not in the smoke data dir: %s" % path)
		return
	var text := '[gd_resource type="Resource" script_class="RSSettings" format=3]\n\n' \
		+ '[ext_resource type="Script" uid="uid://dnej81t16ud80" path="res://classes/RSSettings.gd" id="1_rsset"]\n\n' \
		+ '[resource]\nscript = ExtResource("1_rsset")\nkevin_channel_extras = true\nchat_notifications_enabled = false\n' \
		+ 'discord_url = "https://discord.gg/smokeDiagOld"\nthanks_min_bits = 9\n'
	_write_test_file(path, text)
	var check := func(r: RSSettings) -> bool:
		return r != null and r.share_diagnostics_enabled == false and r.kevin_channel_extras == true \
			and r.chat_notifications_enabled == false and r.discord_url == "https://discord.gg/smokeDiagOld" \
			and r.thanks_min_bits == 9
	var default_off: bool = RSSettings.new().share_diagnostics_enabled == false
	var old: RSSettings = ResourceLoader.load(path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
	var loaded_ok: bool = check.call(old) and old.migrated_keys.is_empty()
	var resaved_ok := false
	var key_not_written := false
	if old != null and ResourceSaver.save(old, resaved_path) == OK:
		var again: RSSettings = ResourceLoader.load(resaved_path, "", ResourceLoader.CACHE_MODE_IGNORE) as RSSettings
		resaved_ok = check.call(again)
		key_not_written = not _read_test_file(resaved_path).contains("share_diagnostics_enabled")
	old = null
	_remove_test_file(path)
	_remove_test_file(resaved_path)
	var cleaned: bool = not FileAccess.file_exists(path) and not FileAccess.file_exists(resaved_path)
	_report(NAME, default_off and loaded_ok and resaved_ok and key_not_written and cleaned,
		"default_off=%s old_file_loads_off_keeps_values=%s resaved=%s key_not_written=%s cleaned=%s" % [
		default_off, loaded_ok, resaved_ok, key_not_written, cleaned])
