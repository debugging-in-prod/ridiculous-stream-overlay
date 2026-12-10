# Shared sound-effect helper: one bus, one loader, one player builder.
#
# Bus rule: players built here play on the "SFX" bus. ensure_bus() creates it
# at runtime (0 dB, sends to Master) the first time a player is built, so a
# fresh clone and an existing checkout behave the same and no
# default_bus_layout.tres is needed. A 0 dB bus that sends to Master sounds the
# same as playing on Master directly; loudness stays per player (volume_db).
# Used by Cheer! (RSCheer) and the slots (RSSlots). The physics pool, the
# jumpscare player and RS.play_sfx still use their scene players.
class_name RSSfx

const BUS := &"SFX"

static var _log: TwitchLogger = TwitchLogger.new(&"RSSfx")


## Adds the SFX bus (0 dB, send to Master) if it doesn't exist yet. Safe to
## call any number of times; also works with the headless dummy audio driver.
static func ensure_bus() -> void:
	if AudioServer.get_bus_index(BUS) != -1:
		return
	var idx := AudioServer.bus_count
	AudioServer.add_bus(idx)
	AudioServer.set_bus_name(idx, BUS)
	AudioServer.set_bus_volume_db(idx, 0.0)
	AudioServer.set_bus_send(idx, &"Master")
	_log.i("RSSfx: created bus %s (index %d) -> Master" % [BUS, idx])


## The imported stream when Godot has imported `path`; otherwise (a checkout
## whose .godot cache predates the file) the .mp3 / .ogg is decoded directly.
## Returns null when neither works; the caller logs that its own way.
static func load_stream(path: String) -> AudioStream:
	if ResourceLoader.exists(path):
		var snd := ResourceLoader.load(path) as AudioStream
		if snd:
			return snd
	if FileAccess.file_exists(path):
		var bytes := FileAccess.get_file_as_bytes(path)
		if not bytes.is_empty():
			var raw := _decode(path, bytes)
			if raw and raw.get_length() > 0.0:
				return raw
	return null


static func _decode(path: String, bytes: PackedByteArray) -> AudioStream:
	match path.get_extension().to_lower():
		"mp3":
			var mp3 := AudioStreamMP3.new()
			mp3.data = bytes
			return mp3
		"ogg":
			return AudioStreamOggVorbis.load_from_buffer(bytes)
	return null


## A stopped player named node_name for `stream` (may be null: then play()
## never starts it) on the SFX bus at volume_db. Not added to the tree.
static func make_player(node_name: String, stream: AudioStream, volume_db: float = 0.0) -> AudioStreamPlayer:
	ensure_bus()
	var player := AudioStreamPlayer.new()
	player.name = node_name
	player.stream = stream
	player.volume_db = volume_db
	player.bus = BUS
	return player


## Starts `player` (already in the tree) if it has a stream, and logs it.
static func play(player: AudioStreamPlayer) -> void:
	if not player.stream:
		return
	player.play()
	_log.i("RSSfx: %s bus=%s volume_db=%s" % [player.name, player.bus, player.volume_db])


## make_player + parent.add_child + play, in that order. Returns the player.
static func spawn(parent: Node, node_name: String, stream: AudioStream, volume_db: float = 0.0) -> AudioStreamPlayer:
	var player := make_player(node_name, stream, volume_db)
	parent.add_child(player)
	play(player)
	return player
