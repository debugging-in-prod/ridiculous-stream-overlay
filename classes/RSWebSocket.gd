extends Node
class_name RSWebSocket

## Websocket client that reconnects on its own with exponential backoff (1, 2,
## 4 ... MAX_BACKOFF_S seconds; back to 1 after a successful connection). It
## polls itself in _process and closes when it leaves the tree.

signal connection_established
signal connection_closed
## One complete frame.
signal message_received(message: PackedByteArray)
signal connection_state_changed(state: WebSocketPeer.State)

const MAX_BACKOFF_S := 60.0

static var _log: RSLog = RSLog.new(&"RSWebSocket")

var connection_url: String = ""
## False: a closed connection stays closed. open_connection() turns it on,
## close() turns it off.
var auto_reconnect: bool = false
var connection_state: WebSocketPeer.State = WebSocketPeer.STATE_CLOSED

var is_open: bool:
	get: return _peer.get_ready_state() == WebSocketPeer.STATE_OPEN
var is_closed: bool:
	get: return _peer.get_ready_state() == WebSocketPeer.STATE_CLOSED

var _peer := WebSocketPeer.new()
var _tries: int = 0
# A connection attempt is waiting out its backoff.
var _connecting: bool = false


func open_connection() -> void:
	auto_reconnect = true
	_connect_after_backoff()


func close(status: int = 1000, reason: String = "Normal Closure") -> void:
	auto_reconnect = false
	_peer.close(status, reason)


func send_text(message: String) -> Error:
	return _peer.send_text(message)


func _exit_tree() -> void:
	if is_open:
		_peer.close(1000, "client closed")


func _process(_delta: float) -> void:
	if connection_url.is_empty():
		return
	if is_closed and auto_reconnect:
		_connect_after_backoff()
	_peer.poll()
	var state: WebSocketPeer.State = _peer.get_ready_state()
	if state != connection_state:
		_set_state(state)
	# A handler may have closed the socket or taken this node out of the tree.
	while is_inside_tree() and is_open and _peer.get_available_packet_count() > 0:
		message_received.emit(_peer.get_packet())


func _set_state(state: WebSocketPeer.State) -> void:
	connection_state = state
	connection_state_changed.emit(state)
	if state == WebSocketPeer.STATE_OPEN:
		_tries = 0
		_log.i("connected")
		connection_established.emit()
	elif state == WebSocketPeer.STATE_CLOSED:
		_log.i("connection closed [%d]" % _peer.get_close_code())
		connection_closed.emit()


func _connect_after_backoff() -> void:
	if _connecting or not is_closed or not is_inside_tree():
		return
	_connecting = true
	var wait_s: float = minf(pow(2.0, _tries), MAX_BACKOFF_S)
	_tries += 1
	await get_tree().create_timer(wait_s, true, false, true).timeout
	_connecting = false
	# close() or a restart may have happened during the wait.
	if not auto_reconnect or not is_inside_tree() or not is_closed:
		return
	var err: Error = _peer.connect_to_url(connection_url)
	if err != OK:
		_log.e("could not connect: %s" % error_string(err))
