extends SceneTree
## Test double for tests/verify_isolation.sh step 11 (self_check --auth cases).
## Not part of the app. Run in a throwaway project (no autoloads), like
## tests/self_check_auth.gd. Only fake sentinel values ever reach it.
##
## Two modes, chosen by the environment:
##
## 1. RSO_FAKE_MAKE_AUTH_DIR=<dir>: write <dir>/auth.conf and
##    <dir>/encryption_key.cfg the way Twitcher does (OAuthToken._persist_tokens,
##    CryptoKeyProvider: AES-ECB, PKCS#7, base64) and quit (exit 0, 1 on error).
##      RSO_FAKE_KEY            the 32-hex-char encryption key
##      RSO_FAKE_ACCESS_TOKEN   access token to store
##      RSO_FAKE_REFRESH_TOKEN  refresh token to store (empty: the key is still
##                              written, as an encrypted "", the way Twitcher
##                              does for a sign-in with no refresh token)
##      RSO_FAKE_EXPIRED=1      expire_date in the past (else one hour ahead)
##
## 2. Otherwise serve on 127.0.0.1 (random ports) until RSO_FAKE_SECS (default
##    180) have passed:
##    - a nivek overlay relay: reads the first frame; the hello with
##      RSO_FAKE_GOOD_DEVICE_TOKEN gets one event frame and a "ready" frame
##      (with enabled_subscription_types), anything else close 1008
##      "handshake failed", as cmd/core-api/endpoints/overlay/connect.go does;
##      except the hello with RSO_FAKE_NOREADY_DEVICE_TOKEN (if set), which
##      gets two frames that are neither "ready" nor "event" (a non-event
##      JSON frame and a non-JSON one) and then a normal close 1000;
##    - a Twitch /oauth2/validate: "Authorization: OAuth
##      <RSO_FAKE_GOOD_ACCESS_TOKEN>" gets 200 with client_id
##      RSO_FAKE_CLIENT_ID, anything else 401.
##    Writes "ws=<port> http=<port>" to RSO_FAKE_PORT_FILE once listening, and
##    appends one line per request to RSO_FAKE_LOG, e.g.
##      ws hello type=hello since_raw=0 keys=since,token,type token=good
##    (since_raw: the digits of a plain JSON integer "since", else "other";
##    token: good, noready or bad)
##      http GET /oauth2/validate auth=good
##    (whether a token matched, never a value).

var _ws_server := TCPServer.new()
var _http_server := TCPServer.new()
var _ws_peers: Array[Dictionary] = []
var _http_peers: Array[Dictionary] = []
var _deadline := 0
var _good_device := ""
var _noready_device := ""
var _good_access := ""
var _client_id := ""
var _log_path := ""


func _initialize() -> void:
	var make_dir := OS.get_environment("RSO_FAKE_MAKE_AUTH_DIR")
	if not make_dir.is_empty():
		quit(_make_auth(make_dir))
		return
	_good_device = OS.get_environment("RSO_FAKE_GOOD_DEVICE_TOKEN")
	_noready_device = OS.get_environment("RSO_FAKE_NOREADY_DEVICE_TOKEN")
	_good_access = OS.get_environment("RSO_FAKE_GOOD_ACCESS_TOKEN")
	_client_id = OS.get_environment("RSO_FAKE_CLIENT_ID")
	_log_path = OS.get_environment("RSO_FAKE_LOG")
	var secs := OS.get_environment("RSO_FAKE_SECS").to_int()
	_deadline = Time.get_ticks_msec() + (secs if secs > 0 else 180) * 1000
	if _ws_server.listen(0, "127.0.0.1") != OK or _http_server.listen(0, "127.0.0.1") != OK:
		printerr("fake server: listen failed")
		quit(1)
		return
	var port_file := OS.get_environment("RSO_FAKE_PORT_FILE")
	var tmp := port_file + ".tmp"
	var f := FileAccess.open(tmp, FileAccess.WRITE)
	if f == null:
		quit(1)
		return
	f.store_string("ws=%d http=%d\n" % [_ws_server.get_local_port(), _http_server.get_local_port()])
	f.close()
	DirAccess.rename_absolute(tmp, port_file)


func _process(_delta: float) -> bool:
	_poll_ws()
	_poll_http()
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


func _poll_http() -> void:
	while _http_server.is_connection_available():
		_http_peers.append({"tcp": _http_server.take_connection(), "buf": PackedByteArray(), "answered": 0})
	for p in _http_peers.duplicate():
		var tcp: StreamPeerTCP = p["tcp"]
		tcp.poll()
		if tcp.get_status() != StreamPeerTCP.STATUS_CONNECTED:
			_http_peers.erase(p)
			continue
		if p["answered"] > 0:
			if Time.get_ticks_msec() - int(p["answered"]) > 1000:
				tcp.disconnect_from_host()
				_http_peers.erase(p)
			continue
		var n := tcp.get_available_bytes()
		if n > 0:
			var r: Array = tcp.get_data(n)
			if r[0] == OK:
				var buf: PackedByteArray = p["buf"]
				buf.append_array(r[1])
				p["buf"] = buf
		var text: String = (p["buf"] as PackedByteArray).get_string_from_utf8()
		var end := text.find("\r\n\r\n")
		if end < 0:
			continue
		var lines := text.substr(0, end).split("\r\n")
		var req := lines[0].split(" ")
		var method := req[0] if req.size() > 0 else ""
		var path := req[1] if req.size() > 1 else ""
		var auth := ""
		for i in range(1, lines.size()):
			var c := lines[i].find(":")
			if c > 0 and lines[i].substr(0, c).strip_edges().to_lower() == "authorization":
				auth = lines[i].substr(c + 1).strip_edges()
		var good := not _good_access.is_empty() and auth == "OAuth " + _good_access
		_log("http %s %s auth=%s" % [method, path.get_slice("?", 0), "good" if good else ("bad" if not auth.is_empty() else "none")])
		var status := "401 Unauthorized"
		var body := JSON.stringify({"status": 401, "message": "invalid access token"})
		if method == "GET" and path.begins_with("/oauth2/validate") and good:
			status = "200 OK"
			body = JSON.stringify({"client_id": _client_id, "login": "rso_fake_login", "scopes": ["bits:read", "channel:read:redemptions"], "user_id": "1", "expires_in": 7200})
		var body_bytes := body.to_utf8_buffer()
		var head := "HTTP/1.1 %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\nConnection: close\r\n\r\n" % [status, body_bytes.size()]
		var out := head.to_utf8_buffer()
		out.append_array(body_bytes)
		tcp.put_data(out)
		p["answered"] = Time.get_ticks_msec()


func _make_auth(dir: String) -> int:
	var key := OS.get_environment("RSO_FAKE_KEY")
	if key.to_utf8_buffer().size() != 32:
		printerr("fake server: RSO_FAKE_KEY must be 32 characters")
		return 1
	var kc := ConfigFile.new()
	kc.set_value("dev.kani.oouch", "encryption", key)
	if kc.save(dir.path_join("encryption_key.cfg")) != OK:
		return 1
	var expire := int(Time.get_unix_time_from_system()) + 3600
	if OS.get_environment("RSO_FAKE_EXPIRED") == "1":
		expire = int(Time.get_unix_time_from_system()) - 600
	var cfg := ConfigFile.new()
	var section := "Auth-4293" # rs_main.tscn OAuthToken._identifier
	cfg.set_value(section, "expire_date", expire)
	cfg.set_value(section, "type", &"User Access Token")
	cfg.set_value(section, "access_token", _encrypt(OS.get_environment("RSO_FAKE_ACCESS_TOKEN"), key))
	# Always written, as OAuthToken._persist_tokens does: "" (no refresh
	# token) becomes one encrypted padding block, never an empty value.
	cfg.set_value(section, "refresh_token", _encrypt(OS.get_environment("RSO_FAKE_REFRESH_TOKEN"), key))
	cfg.set_value(section, "scopes", "bits:read,channel:read:redemptions")
	return 0 if cfg.save(dir.path_join("auth.conf")) == OK else 1


static func _encrypt(value: String, key: String) -> String:
	var data := value.to_utf8_buffer()
	var pad := 16 - (data.size() % 16)
	for i in range(pad):
		data.append(pad)
	var aes := AESContext.new()
	aes.start(AESContext.MODE_ECB_ENCRYPT, key.to_utf8_buffer())
	var enc := aes.update(data)
	aes.finish()
	return Marshalls.raw_to_base64(enc)
