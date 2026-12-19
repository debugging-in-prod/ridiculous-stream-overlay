## Plays the streamer's local custom media (M5 Task 2): the sounds and .ogv
## videos imported through RSCustomMedia (classes/RSCustomMedia.gd) into the
## media folder (custom_media/ in the data folder, RSCustomMedia.absolute_path).
## Everything is read from that folder on this PC;
## nothing is uploaded, hosted or downloaded.
##
## No class_name on purpose (RSBoot's class cache check stays untouched):
##   const CustomMediaPlayer := preload("res://classes/RSCustomMediaPlayer.gd")
## RS.custom_media_player is one created by RSMain.start_everything() under
## Modules. It opens no connection and receives no events itself, so it is not
## a source for the startup rule; the channel-point trigger reaches it through
## RSCustom.on_channel_points_redeemed, which only runs after Start.
##
## Ways to play an entry:
## - play(id): the entry with this id (the config window's Preview button).
## - play_by_name(media_name): the first entry whose display name is exactly it
##   (for effects and code: RS.custom_media_player.play_by_name("Honk")).
## - play_reward(title): RSCustom calls it for a channel-point reward title no
##   built-in effect uses; an entry named exactly like the reward plays.
##
## Audio: one AudioStreamPlayer per play on the Effects bus (RSSfx.BUS), so the
## "Effects volume" slider scales it; freed when it finishes. At most
## MAX_AUDIO_PLAYERS at once (the oldest is stopped and freed for a new one).
## Video: one VideoStreamPlayer on its own CanvasLayer (VIDEO_LAYER, under the
## jumpscare layer), inside a full-viewport AspectRatioContainer, so the video
## is scaled to fit the overlay with its aspect ratio kept and centered. Also
## on the Effects bus. One video at a time: a new one replaces the one playing.
## Hidden and its stream dropped (video_ended reason "failed", last_error says
## why) when it finishes, is stopped, doesn't start playing within
## VIDEO_START_TIMEOUT_S, or starts but shows no decoded frame within
## VIDEO_FRAME_POLL_FRAMES frames (both: a .ogv whose header is fine but whose
## body is damaged; RSCustomMedia only checks video headers at import). The
## no-frame check is skipped headless, where no frame texture is ever made
## (require_video_frame).
## A missing, empty, unsafe or undecodable file is refused up front (play_*
## returns false, last_error says why, a warning line is logged); nothing is
## shown and no error is raised.
## Every Control here ignores the mouse, so the overlay stays click-through.
## Works the same on Windows and Linux (core Godot players only).
extends Node

const CustomMediaStore := preload("res://classes/RSCustomMedia.gd")

## Above the overlay panels, below the jumpscare layer (128 in rs_main.tscn).
const VIDEO_LAYER := 100
const MAX_AUDIO_PLAYERS := 8
## A video that is not playing this long after play() is dropped.
const VIDEO_START_TIMEOUT_S := 1.5
## Process frames a playing video gets to show its first decoded frame (a
## texture with a size) before it is dropped as undecodable. ~0.5 s at 60 fps.
const VIDEO_FRAME_POLL_FRAMES := 30
## Extra seconds past a video's length before it is hidden anyway (in case
## `finished` never comes).
const VIDEO_END_GRACE_S := 2.0
const DEFAULT_ASPECT := 16.0 / 9.0
const AUDIO_PLAYER_NAME := "custom_media_audio"

## A video stopped showing: finished, stopped, replaced or failed to start.
signal video_ended(id: String, reason: String)

## The store to read entries from; null = RS.custom_media (tests set their own).
var store: CustomMediaStore
## Live audio players, oldest first.
var audio_players: Array[AudioStreamPlayer] = []
var video_layer: CanvasLayer
var video_box: AspectRatioContainer
var video_player: VideoStreamPlayer
## Id of the video showing ("" when none).
var video_id: String = ""
## Why the last play_* call refused, or "" after one that started.
var last_error: String = ""
## Counters (read by the smoke test).
var plays_started: int = 0
var plays_refused: int = 0
var videos_failed: int = 0
## Bumped on every video start and stop, so a stale watchdog does nothing.
var _video_gen: int = 0
## True: a playing video that shows no decoded frame within
## VIDEO_FRAME_POLL_FRAMES is dropped as failed. Off headless (no frame
## texture is ever produced there), on everywhere else (Windows, X11, Wayland,
## macOS). Tests switch it on to exercise the fallback.
var require_video_frame: bool = requires_video_frame(DisplayServer.get_name())
## Frames the first-frame poll lasts (VIDEO_FRAME_POLL_FRAMES; tests shorten
## it so a 1 s clip can't finish before the poll ends).
var video_frame_poll_frames: int = VIDEO_FRAME_POLL_FRAMES
## Tests only: when valid, called with no arguments instead of
## video_player.get_video_texture() while polling for the first frame (lets a
## headless test fake "no frame" or "a 64x48 frame").
var video_texture_probe: Callable = Callable()

static var _log: TwitchLogger = TwitchLogger.new(&"RSCustomMediaPlayer")


func _ready() -> void:
	_build_video_nodes()


func _build_video_nodes() -> void:
	if video_layer != null:
		return
	video_layer = CanvasLayer.new()
	video_layer.name = &"custom_media_video_layer"
	video_layer.layer = VIDEO_LAYER
	video_layer.visible = false
	add_child(video_layer)
	video_box = AspectRatioContainer.new()
	video_box.name = &"custom_media_video_box"
	video_box.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	video_box.stretch_mode = AspectRatioContainer.STRETCH_FIT
	video_box.alignment_horizontal = AspectRatioContainer.ALIGNMENT_CENTER
	video_box.alignment_vertical = AspectRatioContainer.ALIGNMENT_CENTER
	video_box.ratio = DEFAULT_ASPECT
	video_box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	video_layer.add_child(video_box)
	video_player = VideoStreamPlayer.new()
	video_player.name = &"custom_media_video"
	video_player.expand = true
	video_player.mouse_filter = Control.MOUSE_FILTER_IGNORE
	video_player.bus = RSSfx.BUS
	video_player.finished.connect(_on_video_finished)
	video_box.add_child(video_player)


func _store() -> CustomMediaStore:
	return store if store != null else RS.custom_media


# =============================== play =========================================
## Plays the entry with this id. True when it started.
func play(id: String) -> bool:
	var s := _store()
	if s == null:
		return _refuse("no media store")
	var entry: Dictionary = s.find_entry(id)
	if entry.is_empty():
		return _refuse("no media with id '%s'" % id)
	return play_entry(entry)


## Plays the first entry named exactly `media_name`. True when it started.
func play_by_name(media_name: String) -> bool:
	var s := _store()
	if s == null:
		return _refuse("no media store")
	var entry: Dictionary = s.find_entry_by_name(media_name)
	if entry.is_empty():
		return _refuse("no media named '%s'" % media_name)
	return play_entry(entry)


## Channel-point reward hook (RSCustom): plays the entry named like the reward
## when there is one. False (and nothing logged as a problem) when none is.
func play_reward(title: String) -> bool:
	var s := _store()
	if s == null or s.find_entry_by_name(title).is_empty():
		return false
	_log.i("Reward '%s' plays custom media" % title)
	return play_by_name(title)


func play_entry(entry: Dictionary) -> bool:
	var s := _store()
	if s == null:
		return _refuse("no media store")
	var why: String = s.validate_entry(entry)
	if not why.is_empty():
		return _refuse("'%s' can't be played: %s" % [str(entry.get("name", "?")), why])
	var kind: String = str(entry.get("kind", ""))
	if kind == CustomMediaStore.KIND_AUDIO:
		return _play_audio(entry)
	if kind == CustomMediaStore.KIND_VIDEO:
		return _play_video(entry)
	return _refuse("'%s' has an unknown kind" % str(entry.get("name", "?")))


func _refuse(reason: String) -> bool:
	last_error = reason
	plays_refused += 1
	_log.w("Custom media not played: %s" % reason)
	return false


# =============================== audio ========================================
func _play_audio(entry: Dictionary) -> bool:
	var stream := _store().load_entry(entry) as AudioStream
	if stream == null:
		return _refuse("'%s' could not be decoded" % str(entry.get("name", "?")))
	while audio_players.size() >= MAX_AUDIO_PLAYERS:
		_free_audio_player(audio_players[0])
	var player: AudioStreamPlayer = RSSfx.make_player(AUDIO_PLAYER_NAME, stream)
	player.set_meta(&"custom_media_id", str(entry.get("id", "")))
	add_child(player, true)
	audio_players.append(player)
	player.finished.connect(_free_audio_player.bind(player))
	player.play()
	last_error = ""
	plays_started += 1
	return true


func _free_audio_player(player: AudioStreamPlayer) -> void:
	audio_players.erase(player)
	if is_instance_valid(player):
		player.stop()
		player.queue_free()


## Stops every sound (and frees its player).
func stop_audio() -> void:
	for p: AudioStreamPlayer in audio_players.duplicate():
		_free_audio_player(p)


# =============================== video ========================================
func _play_video(entry: Dictionary) -> bool:
	_build_video_nodes()
	var stream := _store().load_entry(entry) as VideoStream
	if stream == null:
		return _refuse("'%s' is not a playable .ogv" % str(entry.get("name", "?")))
	if not video_id.is_empty():
		_end_video("replaced")
	_video_gen += 1
	var gen: int = _video_gen
	video_id = str(entry.get("id", ""))
	video_box.ratio = DEFAULT_ASPECT
	video_player.stream = stream
	video_layer.visible = true
	video_player.play()
	last_error = ""
	plays_started += 1
	_watch_video(gen)
	return true


## Whether a display server produces video frame textures to wait for: every
## one but "headless".
static func requires_video_frame(display_server_name: String) -> bool:
	return display_server_name != "headless"


## True when `tex` is a decoded frame (exists and has a size).
static func is_video_frame(tex: Texture2D) -> bool:
	return tex != null and tex.get_width() > 0 and tex.get_height() > 0


## Watchdog (not awaited by play): drops the video when it doesn't start
## playing in time, or (require_video_frame) when it plays but no decoded frame
## shows up within video_frame_poll_frames frames; fits the box to the video's
## aspect ratio from that first frame; hides it after its length if `finished`
## never came. Every drop is "failed" with last_error set and a warning logged.
func _watch_video(gen: int) -> void:
	var deadline: int = Time.get_ticks_msec() + int(VIDEO_START_TIMEOUT_S * 1000.0)
	while gen == _video_gen and not video_player.is_playing() and Time.get_ticks_msec() < deadline:
		await get_tree().process_frame
	if gen != _video_gen:
		return
	if not video_player.is_playing():
		videos_failed += 1
		last_error = "the video did not start playing (damaged or unusual .ogv)"
		_log.w("Custom media: %s; hidden again" % last_error)
		_end_video("failed")
		return
	# Aspect ratio from the first decoded frame. No frame within the poll:
	# dropped as failed (good header, damaged body), except headless, where the
	# default 16:9 box stays and it plays on.
	var got_frame := false
	for i in video_frame_poll_frames:
		if gen != _video_gen:
			return
		var tex: Texture2D = video_texture_probe.call() if video_texture_probe.is_valid() else video_player.get_video_texture()
		if is_video_frame(tex):
			video_box.ratio = float(tex.get_width()) / float(tex.get_height())
			got_frame = true
			break
		await get_tree().process_frame
	if gen != _video_gen:
		return
	if not got_frame and require_video_frame:
		videos_failed += 1
		last_error = "the video showed no picture (damaged or unusual .ogv)"
		_log.w("Custom media: %s; hidden again" % last_error)
		_end_video("failed")
		return
	var length: float = video_player.get_stream_length()
	if length <= 0.0:
		return
	await get_tree().create_timer(length + VIDEO_END_GRACE_S).timeout
	if gen == _video_gen and not video_id.is_empty():
		_end_video("timeout")


## Deferred: `finished` is emitted from inside the VideoStreamPlayer's own
## processing, so its stream is not dropped from there.
func _on_video_finished() -> void:
	if not video_id.is_empty():
		_end_video_if_current.call_deferred(_video_gen, "finished")


func _end_video_if_current(gen: int, reason: String) -> void:
	if gen == _video_gen and not video_id.is_empty():
		_end_video(reason)


## Stops the video showing (if any), hides it and drops its stream.
func stop_video() -> void:
	if not video_id.is_empty():
		_end_video("stopped")


func _end_video(reason: String) -> void:
	_video_gen += 1
	var id: String = video_id
	video_id = ""
	if is_instance_valid(video_player):
		video_player.stop()
		video_player.stream = null
	if is_instance_valid(video_layer):
		video_layer.visible = false
	video_ended.emit(id, reason)


func is_video_showing() -> bool:
	return not video_id.is_empty() and is_instance_valid(video_layer) and video_layer.visible


# =============================== other ========================================
## Stops whatever plays this entry (before it is removed: on Windows an open
## file can't be deleted).
func stop_id(id: String) -> void:
	if id.is_empty():
		return
	if video_id == id:
		_end_video("stopped")
	for p: AudioStreamPlayer in audio_players.duplicate():
		if is_instance_valid(p) and str(p.get_meta(&"custom_media_id", "")) == id:
			_free_audio_player(p)


func stop_all() -> void:
	stop_audio()
	stop_video()
