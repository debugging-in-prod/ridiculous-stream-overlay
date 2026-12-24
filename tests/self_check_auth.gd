extends SceneTree
## Headless helper for the opt-in authenticated check of tests/self_check.sh /
## tests/self_check.ps1 (--auth / -Auth). Not a test scene and not part of the
## app: the self-check copies it into a throwaway project (no autoloads, no RS,
## an empty user://) and runs it with
##   godot --headless --path <throwaway project> --script res://self_check_auth.gd
## so nothing here touches the real user data dir except reading its files.
##
## Input comes only from the environment (never argv, which other processes can
## read):
##   RSO_SC_USER_DIR    the app's real user:// folder (nivek_relay_cursor.txt is
##                      read from it, read-only).
##   RSO_SC_SETTINGS    path of settings.tres (device token, relay URL;
##                      read-only).
##   RSO_SC_ENV_FILE    path of nivek_relay.env (read-only).
##   NIVEK_DEVICE_TOKEN, NIVEK_RELAY_URL   as RSNivekRelay reads them.
##
## Output: one line, "RSO_SC PASS|FAIL|SKIP relay_auth <detail>"; the
## self-check forwards only that line and drops the rest of Godot's output.
##
## Check:
##   relay_auth    opens the relay WebSocket (URL as RSNivekRelay._url()
##                 resolves it), sends the hello frame exactly as
##                 RSNivekRelay._on_open() does ({"type":"hello","token":...,
##                 "since":<cursor>}, JSON.stringify) and waits for nivek's
##                 answer. The cursor is the overlay's saved one, read as
##                 RSNivekRelay.read_cursor_file does (nivek_relay_cursor.txt,
##                 else a complete .tmp; 0 without one) and never written, so
##                 only the backlog the overlay hasn't handled yet is replayed
##                 and the check ends sooner.
##                 nivek (cmd/core-api/endpoints/overlay/connect.go) sends
##                 nothing before the hello is authenticated; on success it
##                 replays the backlog as "event" frames, then sends "ready";
##                 a bad token gets close code 1008 ("handshake failed") with no
##                 frame. So: "ready" = PASS; an event frame and then a close or
##                 the timeout = PASS too (authenticated, the replay was cut
##                 short); a close or timeout before "ready" or any event frame
##                 = FAIL (other frames alone don't count). Event
##                 frames are counted and dropped, never acted on or printed.
##                 The socket is closed afterwards.
##
## Safety: no token is printed, logged or put on argv. Nothing is written:
## FileAccess.READ only, and the relay cursor is never written or folded back
## from its .tmp.

const RELAY_URL_DEFAULT := "wss://peanutbudderbot.com/api/overlay/connect" # RSSettings.nivek_relay_url
const TIMEOUT_S := 15.0
const CLOSE_POLICY_VIOLATION := 1008
const CURSOR_FILE := "nivek_relay_cursor.txt" # RSNivekRelay._CURSOR_PATH
const CURSOR_TMP_FILE := "nivek_relay_cursor.txt.tmp" # RSNivekRelay._CURSOR_TMP_PATH


func _initialize() -> void:
	_run.call_deferred()


func _run() -> void:
	await _check_relay()
	quit(0)


func _out(status: String, check: String, detail: String) -> void:
	print("RSO_SC %s %s %s" % [status, check, detail])


# --- settings / env resolution (RSNivekRelay._from_env / _url / _token) ------

func _env_file_value(key: String) -> String:
	var path := OS.get_environment("RSO_SC_ENV_FILE")
	if path.is_empty() or not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var val := ""
	while not f.eof_reached():
		var line := f.get_line().strip_edges()
		if line.is_empty() or line.begins_with("#"):
			continue
		var eq := line.find("=")
		if eq <= 0:
			continue
		if line.substr(0, eq).strip_edges() != key:
			continue
		var v := line.substr(eq + 1).strip_edges()
		if v.length() >= 2 and ((v.begins_with("\"") and v.ends_with("\"")) or (v.begins_with("'") and v.ends_with("'"))):
			v = v.substr(1, v.length() - 2)
		val = v
	f.close()
	return val.strip_edges()


func _from_env(key: String) -> String:
	var v := OS.get_environment(key).strip_edges()
	if not v.is_empty():
		return v
	return _env_file_value(key)


## [present, value] of KEY in the [resource] section of settings.tres (the
## value parsed as a Godot variant, so string escapes are undone).
func _settings_value(key: String) -> Array:
	var path := OS.get_environment("RSO_SC_SETTINGS")
	if path.is_empty() or not FileAccess.file_exists(path):
		return [false, ""]
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return [false, ""]
	var in_res := false
	var prefix := key + " = "
	var out: Array = [false, ""]
	while not f.eof_reached():
		var line := f.get_line().trim_suffix("\r")
		if line.begins_with("["):
			in_res = line.begins_with("[resource]")
			continue
		if in_res and line.begins_with(prefix):
			var parsed: Variant = str_to_var(line.substr(prefix.length()))
			out = [true, str(parsed) if parsed != null else ""]
			break
	f.close()
	return out


func _device_token() -> String:
	var v := _from_env("NIVEK_DEVICE_TOKEN")
	if not v.is_empty():
		return v
	return str(_settings_value("nivek_device_token")[1]).strip_edges()


func _relay_url() -> String:
	var v := _from_env("NIVEK_RELAY_URL")
	if not v.is_empty():
		return v
	var s := _settings_value("nivek_relay_url")
	if s[0]:
		return str(s[1]).strip_edges()
	return RELAY_URL_DEFAULT


## The overlay's saved relay cursor, as RSNivekRelay.read_cursor_file reads it
## (the main file, or a complete .tmp ending in "\n", the larger when both are
## valid; 0 when neither). Read-only: the .tmp is never folded back.
func _saved_cursor() -> int:
	var dir := OS.get_environment("RSO_SC_USER_DIR")
	if dir.is_empty():
		return 0
	var main_text := _read_text(dir.path_join(CURSOR_FILE))
	var tmp_text := _read_text(dir.path_join(CURSOR_TMP_FILE))
	var main_ok := _cursor_valid(main_text.strip_edges())
	var tmp_ok := tmp_text.ends_with("\n") and _cursor_valid(tmp_text.strip_edges())
	var main_seq: int = int(main_text.strip_edges()) if main_ok else 0
	var tmp_seq: int = int(tmp_text.strip_edges()) if tmp_ok else 0
	return maxi(main_seq, tmp_seq)


static func _read_text(path: String) -> String:
	if not FileAccess.file_exists(path):
		return ""
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var text := f.get_as_text()
	f.close()
	return text


static func _cursor_valid(s: String) -> bool:
	return s.is_valid_int() and int(s) >= 0


static func _url_host(url: String) -> String:
	var h := url
	var scheme := h.find("://")
	if scheme >= 0:
		h = h.substr(scheme + 3)
	for sep in ["/", "?"]:
		var i := h.find(sep)
		if i >= 0:
			h = h.substr(0, i)
	var at := h.rfind("@")
	if at >= 0:
		h = h.substr(at + 1)
	return h


# --- relay_auth ---------------------------------------------------------------

func _check_relay() -> void:
	const NAME := "relay_auth"
	if _device_token().is_empty():
		_out("FAIL", NAME, "no device token set: NIVEK_DEVICE_TOKEN, nivek_relay.env or the config window's device token field (SETUP.md)")
		return
	var url := _relay_url()
	if url.is_empty():
		_out("FAIL", NAME, "no relay URL set (NIVEK_RELAY_URL / nivek_relay_url is blank: relay disabled)")
		return
	var host := _url_host(url)
	var since := _saved_cursor()
	var ws := WebSocketPeer.new()
	# Without a saved cursor (since 0) the whole backlog is replayed: room for it.
	ws.inbound_buffer_size = 1 << 22
	ws.max_queued_packets = 1 << 15
	var err := ws.connect_to_url(url)
	if err != OK:
		_out("FAIL", NAME, "%s: could not open the connection (%s)" % [host, error_string(err)])
		return

	var deadline := Time.get_ticks_msec() + int(TIMEOUT_S * 1000.0)
	var opened := false
	var sent := false
	var events := 0
	var frames := 0
	var ready := false
	var subs_note := ""
	while Time.get_ticks_msec() < deadline:
		ws.poll()
		var state := ws.get_ready_state()
		if state == WebSocketPeer.STATE_OPEN:
			opened = true
			if not sent:
				# Exactly as RSNivekRelay._on_open() builds and sends it, with
				# the overlay's saved cursor (read, never advanced).
				var hello := {
					"type": "hello",
					"token": _device_token(),
					"since": since,
				}
				var send_err := ws.send_text(JSON.stringify(hello))
				hello.clear()
				if send_err != OK:
					_out("FAIL", NAME, "%s: could not send the hello frame (%s)" % [host, error_string(send_err)])
					ws.close()
					return
				sent = true
		# Frames that arrived before a close are still queued: read them first.
		while ws.get_available_packet_count() > 0:
			var pkt := ws.get_packet()
			frames += 1
			var parsed: Variant = JSON.parse_string(pkt.get_string_from_utf8())
			if typeof(parsed) != TYPE_DICTIONARY:
				continue
			var frame: Dictionary = parsed
			match str(frame.get("type", "")):
				"ready":
					ready = true
					if typeof(frame.get("enabled_subscription_types")) == TYPE_ARRAY:
						var types: Array = frame["enabled_subscription_types"]
						subs_note = "; follows from the relay" if types.has("channel.follow") else "; no follow alerts (channel.follow not enabled)"
				"event":
					events += 1
			if ready:
				break
		if ready or state == WebSocketPeer.STATE_CLOSED:
			break
		await process_frame

	var state_end := ws.get_ready_state()
	var code := ws.get_close_code()
	var reason := ws.get_close_reason()
	_close(ws)
	await _wait_closed(ws)

	if ready:
		_out("PASS", NAME, "%s accepted the device token (ready; %d replayed event(s) ignored%s)" % [host, events, subs_note])
	elif events > 0:
		# nivek sends nothing before the hello is authenticated.
		var why := "closed during the replay (code %d)" % code if state_end == WebSocketPeer.STATE_CLOSED else "still replaying after %d s" % int(TIMEOUT_S)
		_out("PASS", NAME, "%s accepted the device token (%d replayed event(s) ignored; %s)" % [host, events, why])
	elif frames > 0:
		_out("FAIL", NAME, "%s answered with %d frame(s) but no ready or event frame; the token was not confirmed" % [host, frames])
	elif not opened:
		_out("FAIL", NAME, "%s: could not connect (network, DNS, TLS or a wrong relay URL)" % host)
	elif state_end == WebSocketPeer.STATE_CLOSED and code == CLOSE_POLICY_VIOLATION:
		_out("FAIL", NAME, "%s rejected the device token (close %d %s): pair again and set the new token (SETUP.md)" % [host, code, _safe_text(reason)])
	elif state_end == WebSocketPeer.STATE_CLOSED:
		_out("FAIL", NAME, "%s closed the connection before accepting the token (close %d %s)" % [host, code, _safe_text(reason)])
	else:
		_out("FAIL", NAME, "%s: no answer to the hello within %d s" % [host, int(TIMEOUT_S)])


func _close(ws: WebSocketPeer) -> void:
	var st := ws.get_ready_state()
	if st == WebSocketPeer.STATE_OPEN or st == WebSocketPeer.STATE_CONNECTING:
		ws.close(1000, "self-check done")


func _wait_closed(ws: WebSocketPeer) -> void:
	var until := Time.get_ticks_msec() + 3000
	while Time.get_ticks_msec() < until:
		ws.poll()
		if ws.get_ready_state() == WebSocketPeer.STATE_CLOSED:
			return
		# Drop anything still arriving; never acted on.
		while ws.get_available_packet_count() > 0:
			ws.get_packet()
		await process_frame


## A server-supplied string, cut down to printable ASCII words.
static func _safe_text(s: String) -> String:
	var re := RegEx.create_from_string("[^A-Za-z0-9 ,.:_-]")
	var t := re.sub(s, "", true).strip_edges().left(80)
	return "\"%s\"" % t
