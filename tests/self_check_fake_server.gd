extends SceneTree
## Test double for tests/verify_isolation.sh step 13 (self_check --auth cases).
## Not part of the app. Run in a throwaway project (no autoloads), like
## tests/self_check_auth.gd. Only fake sentinel values ever reach it.
##
## Serves on 127.0.0.1 (random port) until RSO_FAKE_SECS (default 180) have
## passed: a nivek overlay relay that reads the first frame; the hello with
## RSO_FAKE_GOOD_DEVICE_TOKEN gets one event frame and a "ready" frame (with
## enabled_subscription_types), anything else close 1008 "handshake failed", as
## cmd/core-api/endpoints/overlay/connect.go does; except the hello with
## RSO_FAKE_NOREADY_DEVICE_TOKEN (if set), which gets two frames that are neither
## "ready" nor "event" (a non-event JSON frame and a non-JSON one) and then a
## normal close 1000.
## Writes "ws=<port>" to RSO_FAKE_PORT_FILE once listening, and appends one line
## per request to RSO_FAKE_LOG, e.g.
##   ws hello type=hello since_raw=0 keys=since,token,type token=good
## (since_raw: the digits of a plain JSON integer "since", else "other"; token:
## good, noready or bad; never a value).

var _ws_server := TCPServer.new()
var _ws_peers: Array[Dictionary] = []
var _deadline := 0
var _good_device := ""
var _noready_device := ""
var _log_path := ""


func _initialize() -> void:
	_good_device = OS.get_environment("RSO_FAKE_GOOD_DEVICE_TOKEN")
	_noready_device = OS.get_environment("RSO_FAKE_NOREADY_DEVICE_TOKEN")
	_log_path = OS.get_environment("RSO_FAKE_LOG")
	var secs := OS.get_environment("RSO_FAKE_SECS").to_int()
	_deadline = Time.get_ticks_msec() + (secs if secs > 0 else 180) * 1000
	if _ws_server.listen(0, "127.0.0.1") != OK:
		printerr("fake server: listen failed")
		quit(1)
		return
	var port_file := OS.get_environment("RSO_FAKE_PORT_FILE")
	var tmp := port_file + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		quit(1)
		return
	f.store_string("ws=%d\n" % _ws_server.get_local_port())
	f.close()
	DirAccess.rename_absolute(tmp, port_file)


func _process(_delta: float) -> bool:
	_poll_ws()
	return Time.get_ticks_msec() > _deadline


func _log(line: String) -> void:
	if _log_path.is_empty():
		return
	var f := FileAccess.open(_log_path, FileAccess.READ_WRITE if FileAccess.file_exists(_log_path) else FileAccess.WRITE)
	if f == null:
		return
	f.seek_end()
	f.store_string(line + "\n")
	f.close()


func _poll_ws() -> void:
	while _ws_server.is_connection_available():
		var ws := WebSocketPeer.new()
		ws.accept_stream(_ws_server.take_connection())
		_ws_peers.append({"ws": ws, "done": false, "close_at": 0})
	for p in _ws_peers.duplicate():
		var ws: WebSocketPeer = p["ws"]
		ws.poll()
		var state := ws.get_ready_state()
		if state == WebSocketPeer.STATE_CLOSED:
			_ws_peers.erase(p)
			continue
		if state != WebSocketPeer.STATE_OPEN:
			continue
		# The no-ready answer closes a moment after its frames went out.
		if int(p["close_at"]) > 0 and Time.get_ticks_msec() >= int(p["close_at"]):
			p["close_at"] = 0
			ws.close(1000, "done")
			continue
		while ws.get_available_packet_count() > 0:
			var text := ws.get_packet().get_string_from_utf8()
			if p["done"]:
				continue
			p["done"] = true
			var hello: Variant = JSON.parse_string(text)
			var d: Dictionary = hello if typeof(hello) == TYPE_DICTIONARY else {}
			var keys := PackedStringArray()
			for k in d.keys():
				keys.append(str(k))
			keys.sort()
			var m := RegEx.create_from_string("\"since\":(0|[1-9][0-9]*)[,}]").search(text)
			var since_raw: String = m.get_string(1) if m != null else "other"
			var good := not _good_device.is_empty() and str(d.get("token", "")) == _good_device
			var noready := not good and not _noready_device.is_empty() and str(d.get("token", "")) == _noready_device
			_log("ws hello type=%s since_raw=%s keys=%s token=%s" % [str(d.get("type", "")), since_raw, ",".join(keys), "good" if good else ("noready" if noready else "bad")])
			if noready:
				# Neither "ready" nor "event": the helper must not count these.
				ws.send_text(JSON.stringify({"type": "subscriptions", "enabled_subscription_types": ["channel.follow"]}))
				ws.send_text("not json")
				p["close_at"] = Time.get_ticks_msec() + 300
			elif good:
				ws.send_text(JSON.stringify({"type": "event", "event": {"seq": 1, "id": "fake-1", "kind": "cheer", "ts": 0, "payload": {}}}))
				ws.send_text(JSON.stringify({"type": "ready", "enabled_subscription_types": ["channel.follow"]}))
			else:
				ws.close(1008, "handshake failed")
