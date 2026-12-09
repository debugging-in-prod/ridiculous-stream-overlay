extends Node
class_name RSCheer
## "Cheer!" channel-point reward, split out of RSCustom. Created in code under
## Modules by RSMain.start_everything (RS.cheer). RSCustom keeps forwarders
## (RS.custom.cheer, RS.custom.cheer_plays, RSCustom.CHEER_*, ...).

static var _log: TwitchLogger = TwitchLogger.new(&"RSCheer")

# "Cheer!" channel-point reward (see cheer): applause plus five cheerleaders that
# rise from the bottom edge, bounce, and drop away when the applause ends.
# Generic (not behind kevin_channel_extras). The reward title is
# RS.settings.cheer_reward_title, falling back to CHEER_REWARD_TITLE when empty.
const CHEER_REWARD_TITLE := "Cheer!"
const CHEER_DIR := "res://local_res/cheer/"
const CHEER_SFX := CHEER_DIR + "applause.mp3"
const CHEER_LAYOUT := CHEER_DIR + "layout.json"
const CHEER_GIRL_FILES := [
	"cheer_girl_1_pink.png",
	"cheer_girl_2_blue.png",
	"cheer_girl_3_yellow.png",
	"cheer_girl_4_purple.png",
	"cheer_girl_5_orange.png",
]
# Left edge of each PNG in the original 1280x720 composition (layout.json
# crop_xyxy[0]). Used when layout.json is missing or unreadable.
const CHEER_FALLBACK_X := [0.0, 259.0, 434.0, 727.0, 959.0]
const CHEER_SPRITE_SCALE := 0.5 # the PNGs are 2x; 0.5 gives the ~1280 px wide original
# Just above the follow/raid/sub alerts (EVENT_ALERT_LAYER = 100, top of the
# screen; the cheerleaders sit at the bottom) and below JumpscareLayer (128).
const CHEER_LAYER := 101
const CHEER_GROUP := &"rs_cheer"
const CHEER_RISE := 0.45
const CHEER_DROP := 0.45
const CHEER_STAGGER := 0.15 # max random delay per girl for the rise and the drop
const CHEER_FALLBACK_SECONDS := 5.0 # lifetime if the applause can't be loaded
# Per-girl bounce, in original-composition pixels; height and period are random.
const CHEER_BOUNCE_MIN := 14.0
const CHEER_BOUNCE_MAX := 44.0
const CHEER_BOUNCE_PERIOD_MIN := 0.38
const CHEER_BOUNCE_PERIOD_MAX := 0.62

## Cheer runs started and redemptions dropped (read by tests/smoke_all.gd).
var cheer_plays := 0
var cheer_dropped := 0
## Tests only: > 0 shortens every cheer run to this many seconds.
var cheer_seconds_override := 0.0
var _cheer_active := false
var _cheer_queued := false
var _cheer_loaded := false
var _cheer_textures: Array[Texture2D] = []
var _cheer_x: Array[float] = []
var _cheer_sfx: AudioStream


func start() -> void:
	# Load the cheer sprites + applause once at boot, not on the first redemption.
	_cheer_load_assets.call_deferred()


#region Cheer! reward
## Reward title that triggers cheer(): RS.settings.cheer_reward_title, or
## CHEER_REWARD_TITLE ("Cheer!") when that is empty.
func cheer_reward_title() -> String:
	var title: String = RS.settings.cheer_reward_title if RS.settings else ""
	return title if not title.is_empty() else CHEER_REWARD_TITLE


func is_cheer_running() -> bool:
	return _cheer_active


func is_cheer_queued() -> bool:
	return _cheer_queued


## Length of the applause in seconds, or CHEER_FALLBACK_SECONDS without it.
func cheer_audio_seconds() -> float:
	_cheer_load_assets()
	if _cheer_sfx:
		var length := _cheer_sfx.get_length()
		if length > 0.0:
			return length
	return CHEER_FALLBACK_SECONDS


## "Cheer!" channel-point reward: applause plus five cheerleaders at the bottom
## of the screen for as long as the applause lasts. A redemption while a run is
## playing is queued (at most one) and starts when the current run has finished;
## any further redemption is dropped. The running sound is never cut off.
func cheer() -> void:
	if _cheer_active:
		if _cheer_queued:
			cheer_dropped += 1
			_log.i("Cheer: dropped, one run is playing and one is already queued")
			return
		_cheer_queued = true
		_log.i("Cheer: queued after the current run")
		return
	_cheer_active = true
	var again := true
	while again:
		await _cheer_run()
		again = _cheer_queued
		_cheer_queued = false
	_cheer_active = false


## One run: a CanvasLayer (group CHEER_GROUP, layer CHEER_LAYER) holding the
## sprites and the applause player, freed at the end. Sprites are Node2Ds, not
## Controls, and nothing joins the "UI" group, so the layer stays click-through.
func _cheer_run() -> void:
	_cheer_load_assets()
	if _cheer_textures.is_empty() and _cheer_sfx == null:
		_log.e("Cheer: no assets could be loaded from %s, skipping" % CHEER_DIR)
		return
	cheer_plays += 1
	var duration := cheer_seconds_override if cheer_seconds_override > 0.0 else cheer_audio_seconds()

	var layer := CanvasLayer.new()
	layer.name = "CheerLayer"
	layer.layer = CHEER_LAYER
	layer.add_to_group(CHEER_GROUP)
	add_child(layer)

	# Lay the girls out in original-composition pixels (bottom-aligned, x from
	# layout.json), then scale the group down if the viewport is too small and
	# center it horizontally with its origin on the bottom edge.
	var group_w := 0.0
	var group_h := 0.0
	for i in _cheer_textures.size():
		var size := _cheer_textures[i].get_size() * CHEER_SPRITE_SCALE
		group_w = maxf(group_w, _cheer_x[i] + size.x)
		group_h = maxf(group_h, size.y)
	var vp := get_viewport().get_visible_rect().size
	var fit := 1.0
	if group_w > 0.0 and vp.x > 0.0:
		fit = minf(fit, vp.x / group_w)
	if group_h > 0.0 and vp.y > 0.0:
		fit = minf(fit, vp.y / (group_h + CHEER_BOUNCE_MAX))
	var group := Node2D.new()
	group.name = "Girls"
	group.scale = Vector2(fit, fit)
	group.position = Vector2((vp.x - group_w * fit) / 2.0, vp.y)
	layer.add_child(group)

	# Hidden = fully below the bottom edge, even at the top of a bounce.
	var hidden_y := group_h + CHEER_BOUNCE_MAX + 4.0
	var holders: Array[Node2D] = []
	var rises: Array[Tween] = []
	for i in _cheer_textures.size():
		var tex := _cheer_textures[i]
		# The holder does the rise and the drop; the sprite inside it bounces.
		var holder := Node2D.new()
		holder.position = Vector2(_cheer_x[i], hidden_y)
		group.add_child(holder)
		var spr := Sprite2D.new()
		spr.name = "girl_%d" % (i + 1)
		spr.texture = tex
		spr.centered = false
		spr.scale = Vector2(CHEER_SPRITE_SCALE, CHEER_SPRITE_SCALE)
		spr.offset = Vector2(0.0, -tex.get_height()) # feet on the holder's origin
		holder.add_child(spr)
		holders.append(holder)

		var rise := holder.create_tween()
		rise.tween_interval(randf_range(0.0, CHEER_STAGGER))
		rise.tween_property(holder, "position:y", 0.0, CHEER_RISE) \
			.set_trans(Tween.TRANS_BACK).set_ease(Tween.EASE_OUT)
		rises.append(rise)

		# Independent bounce: |sin| hops with a random height, period and phase.
		var height := randf_range(CHEER_BOUNCE_MIN, CHEER_BOUNCE_MAX)
		var phase := randf_range(0.0, PI)
		var bounce := spr.create_tween().set_loops()
		bounce.tween_method(func(t: float) -> void: spr.position.y = -height * absf(sin(t)),
			phase, phase + PI, randf_range(CHEER_BOUNCE_PERIOD_MIN, CHEER_BOUNCE_PERIOD_MAX))

	var player := AudioStreamPlayer.new()
	player.name = "sfx_cheer"
	player.stream = _cheer_sfx
	layer.add_child(player)
	if _cheer_sfx:
		player.play()
	_log.i("Cheer: run %d (%.2f s, %d sprites)" % [cheer_plays, duration, holders.size()])

	await get_tree().create_timer(duration).timeout
	if not is_instance_valid(layer):
		return
	for tw in rises:
		if tw.is_valid():
			tw.kill()
	for holder in holders:
		var drop := holder.create_tween()
		drop.tween_interval(randf_range(0.0, CHEER_STAGGER))
		drop.tween_property(holder, "position:y", hidden_y, CHEER_DROP) \
			.set_trans(Tween.TRANS_QUAD).set_ease(Tween.EASE_IN)
	await get_tree().create_timer(CHEER_DROP + CHEER_STAGGER + 0.05).timeout
	if is_instance_valid(layer):
		player.stop()
		layer.queue_free()


## Loads the sprites, their x positions and the applause. Missing assets are
## logged and skipped; a later call retries until everything has loaded.
func _cheer_load_assets() -> void:
	if _cheer_loaded:
		return
	var xs := _cheer_layout_x()
	_cheer_textures.clear()
	_cheer_x.clear()
	for i in CHEER_GIRL_FILES.size():
		var tex := _cheer_load_texture(CHEER_DIR + CHEER_GIRL_FILES[i])
		if tex:
			_cheer_textures.append(tex)
			_cheer_x.append(xs[i])
	if _cheer_sfx == null:
		_cheer_sfx = _cheer_load_sfx(CHEER_SFX)
	_cheer_loaded = _cheer_textures.size() == CHEER_GIRL_FILES.size() and _cheer_sfx != null


## Left x of each girl from layout.json (crop_xyxy[0]), else CHEER_FALLBACK_X.
func _cheer_layout_x() -> Array[float]:
	var out: Array[float] = []
	for x in CHEER_FALLBACK_X:
		out.append(float(x))
	if not FileAccess.file_exists(CHEER_LAYOUT):
		_log.w("Cheer: %s not found, using the built-in layout" % CHEER_LAYOUT)
		return out
	var json := JSON.new()
	if json.parse(FileAccess.get_file_as_string(CHEER_LAYOUT)) != OK \
			or not json.data is Dictionary or not json.data.get("girls") is Array:
		_log.w("Cheer: %s is not valid, using the built-in layout" % CHEER_LAYOUT)
		return out
	for girl in json.data["girls"]:
		if not girl is Dictionary:
			continue
		var idx := CHEER_GIRL_FILES.find(str(girl.get("filename", "")))
		var crop = girl.get("crop_xyxy")
		if idx >= 0 and crop is Array and not crop.is_empty() and (crop[0] is float or crop[0] is int):
			out[idx] = float(crop[0])
	return out


## The imported texture when Godot has imported it; otherwise (a checkout whose
## .godot cache predates these files) the PNG is decoded directly.
func _cheer_load_texture(path: String) -> Texture2D:
	if ResourceLoader.exists(path):
		var tex := ResourceLoader.load(path) as Texture2D
		if tex:
			return tex
	if FileAccess.file_exists(path):
		var img := Image.load_from_file(path)
		if img and not img.is_empty():
			return ImageTexture.create_from_image(img)
	_log.e("Cheer: could not load %s" % path)
	return null


## Same fallback as _cheer_load_texture, for the MP3.
func _cheer_load_sfx(path: String) -> AudioStream:
	if ResourceLoader.exists(path):
		var snd := ResourceLoader.load(path) as AudioStream
		if snd:
			return snd
	if FileAccess.file_exists(path):
		var bytes := FileAccess.get_file_as_bytes(path)
		if not bytes.is_empty():
			var mp3 := AudioStreamMP3.new()
			mp3.data = bytes
			if mp3.get_length() > 0.0:
				return mp3
	_log.e("Cheer: could not load %s" % path)
	return null
#endregion
