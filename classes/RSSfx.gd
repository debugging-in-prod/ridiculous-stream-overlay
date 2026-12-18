# Shared sound-effect helper: the two buses, one loader, one player builder.
#
# Bus rule: every sound plays on one of two buses, both 0 dB and sending to
# Master:
# - "Notifications" (NOTIFICATIONS_BUS): chat message / chat notification
#   sounds and the follow / raid / sub alert sound. Never scaled: it stays at
#   full volume whatever the "Effects volume" slider says.
# - "Effects" (BUS): everything else (effects, rewards, widgets, Beer Nye's
#   video, config previews). Scaled by the "Effects volume" slider in the
#   config window (RSSettings.effects_volume_percent, set_effects_volume).
# Both are in res://default_bus_layout.tres (so the editor shows them and keeps
# the `bus` of the scene players); ensure_buses() also creates them at runtime
# when they are missing. Scene players set `bus` in their .tscn; players built
# here get it from make_player(); any other AudioStreamPlayer(2D/3D) or
# VideoStreamPlayer that enters the tree on Master (or an unknown bus) is moved
# to Effects by assign_default_bus (RSMain hooks SceneTree.node_added), so a
# new sound defaults to Effects. The slider scales the bus, never a player:
# per-player loudness (volume_db, e.g. the slots' -8 dB) stays as it was.
# TTS (DisplayServer.tts_speak) bypasses the audio buses: RSCustom scales its
# volume argument with tts_volume() instead.
class_name RSSfx

## The Effects bus (was "SFX" before the slider; same 0 dB send to Master).
const BUS := &"Effects"
const EFFECTS_BUS := BUS
const NOTIFICATIONS_BUS := &"Notifications"
const MASTER_BUS := &"Master"
## Bus volume while the slider is at 0 % (the bus is also muted then).
const SILENT_DB := -80.0
## The TTS volume at 100 % (DisplayServer.tts_speak's 0..100 scale).
const TTS_FULL_VOLUME := 100

## Slider value now applied to the Effects bus (0..100).
static var effects_volume_percent: int = 100

static var _log: TwitchLogger = TwitchLogger.new(&"RSSfx")


## Adds the Notifications and Effects buses (0 dB, send to Master) when they
## don't exist yet (default_bus_layout.tres normally has them). Safe to call any
## number of times; also works with the headless dummy audio driver.
static func ensure_buses() -> void:
	for bus_name: StringName in [NOTIFICATIONS_BUS, EFFECTS_BUS]:
		if AudioServer.get_bus_index(bus_name) != -1:
			continue
		var idx := AudioServer.bus_count
		AudioServer.add_bus(idx)
		AudioServer.set_bus_name(idx, bus_name)
		AudioServer.set_bus_volume_db(idx, 0.0)
		AudioServer.set_bus_send(idx, MASTER_BUS)
		_log.i("RSSfx: created bus %s (index %d) -> Master" % [bus_name, idx])


#region Effects volume
## Clamps a stored slider value to 0..100.
static func clamp_percent(percent: int) -> int:
	return clampi(percent, 0, 100)


## The Effects bus volume for a slider value: muted at 0 %, else the linear
## amplitude percent / 100 in dB (100 % = 0 dB, 50 % = about -6 dB).
static func effects_db_for(percent: int) -> float:
	var p := clamp_percent(percent)
	if p <= 0:
		return SILENT_DB
	return linear_to_db(p / 100.0)


## Applies the "Effects volume" slider to the Effects bus (only that bus: the
## Notifications bus is never touched). 0 % mutes the bus (no linear_to_db(0)
## = -inf). Live: playing sounds follow at once.
static func set_effects_volume(percent: int) -> void:
	ensure_buses()
	effects_volume_percent = clamp_percent(percent)
	var idx := AudioServer.get_bus_index(EFFECTS_BUS)
	if idx == -1:
		return
	AudioServer.set_bus_volume_db(idx, effects_db_for(effects_volume_percent))
	AudioServer.set_bus_mute(idx, effects_volume_percent <= 0)


## Volume for DisplayServer.tts_speak (0..100), which skips the audio buses:
## the full TTS volume scaled by the Effects slider. 0 means "don't speak"
## (RSCustom.speak_tts skips the call rather than relying on each platform's
## TTS engine treating 0 as silence). `percent` < 0 (the default) means the
## slider value now applied.
static func tts_volume(percent: int = -1) -> int:
	var p := effects_volume_percent if percent < 0 else clamp_percent(percent)
	return clampi(roundi(TTS_FULL_VOLUME * p / 100.0), 0, TTS_FULL_VOLUME)
#endregion


#region Default bus
static func is_player(node: Node) -> bool:
	return node is AudioStreamPlayer or node is AudioStreamPlayer2D \
		or node is AudioStreamPlayer3D or node is VideoStreamPlayer


## SceneTree.node_added hook (RSMain): a player that enters the tree on Master,
## the old SFX bus or a bus that doesn't exist goes to Effects. Players already
## on Notifications or Effects are left alone.
static func assign_default_bus(node: Node) -> void:
	if not is_player(node):
		return
	var bus: StringName = node.get(&"bus")
	if bus == EFFECTS_BUS or bus == NOTIFICATIONS_BUS:
		return
	node.set(&"bus", EFFECTS_BUS)
#endregion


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
## never starts it) on `bus` (Effects unless told otherwise) at volume_db. Not
## added to the tree.
static func make_player(node_name: String, stream: AudioStream, volume_db: float = 0.0, bus: StringName = EFFECTS_BUS) -> AudioStreamPlayer:
	ensure_buses()
	var player := AudioStreamPlayer.new()
	player.name = node_name
	player.stream = stream
	player.volume_db = volume_db
	player.bus = bus
	return player


## Starts `player` (already in the tree) if it has a stream, and logs it.
static func play(player: AudioStreamPlayer) -> void:
	if not player.stream:
		return
	player.play()
	_log.i("RSSfx: %s bus=%s volume_db=%s" % [player.name, player.bus, player.volume_db])


## make_player + parent.add_child + play, in that order. Returns the player.
static func spawn(parent: Node, node_name: String, stream: AudioStream, volume_db: float = 0.0, bus: StringName = EFFECTS_BUS) -> AudioStreamPlayer:
	var player := make_player(node_name, stream, volume_db, bus)
	parent.add_child(player)
	play(player)
	return player
