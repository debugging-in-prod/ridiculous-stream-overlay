extends Node
class_name RSLoader

const _IMG_SUPPORTED_EXT := ["png", "jpeg", "jpg", "bmp", "webp", "svg"]

var HOST_PARSER = RegEx.create_from_string("(https://.*?)/")
static var _log: TwitchLogger = TwitchLogger.new(&"RSLoader")

var texture_cache: Dictionary[String, Texture2D] = {}
var audio_cache: Dictionary[String, AudioStream] = {}
var _profile_pic_cache_dir: String:
	get: return RSSettings.get_profile_pics_path()


func load_settings(p_default: RSSettings = null) -> RSSettings:
	var path_to_settings_file := RSSettings.get_settings_filepath()
	if FileAccess.file_exists(path_to_settings_file):
		# A tmp file only survives a save whose final move failed (see
		# save_settings), so one at least as new as the main file holds the latest
		# settings. Modified times have 1 s resolution, hence >=. An older or
		# unreadable tmp is ignored and the main file is used.
		var tmp_path := _settings_tmp_filepath()
		if FileAccess.file_exists(tmp_path) \
				and FileAccess.get_modified_time(tmp_path) >= FileAccess.get_modified_time(path_to_settings_file):
			var newer_tmp := _load_settings_tmp()
			if newer_tmp != null:
				_log.w("[load_settings] %s is newer than %s, using it" % [tmp_path, path_to_settings_file])
				return newer_tmp
		var loaded_settings = ResourceLoader.load(path_to_settings_file)
		if loaded_settings == null:
			_log.w("[load_settings] Failed to load settings or was null: %s" % [path_to_settings_file])
			var from_tmp := _load_settings_tmp()
			return from_tmp if from_tmp != null else p_default
		if loaded_settings is RSSettings:
			return loaded_settings
		_log.e("[load_settings] Expected RSSettings but found %s at %s" % [RSUtl.get_type_string(loaded_settings), path_to_settings_file])
		var tmp_settings := _load_settings_tmp()
		return tmp_settings if tmp_settings != null else p_default
	else:
		# An interrupted save can leave only the temp file behind (see save_settings).
		var from_tmp := _load_settings_tmp()
		if from_tmp != null:
			return from_tmp
		_log.w("[load_settings] Settings file does not exist, skipping load: %s" % [path_to_settings_file])
		save_settings(RS.settings)
		return p_default


## Writes settings.tres atomically: save to a temp file in the same folder, then
## rename it over the real file, so a crash mid-write never truncates it.
func save_settings(p_settings: RSSettings = null) -> Error:
	var path_to_settings_file := RSSettings.get_settings_filepath()
	var tmp_path := _settings_tmp_filepath()
	var result := ResourceSaver.save(RS.settings if p_settings == null else p_settings, tmp_path)
	if result != OK:
		_log.e("Error %d, failed to save settings to %s" % [result, tmp_path])
		return result
	# Linux replaces the destination atomically. On Windows a rename onto an
	# existing file can fail; only then remove the old file and try again.
	# A transient lock (antivirus, indexer) can fail both, so retry a few
	# times with a short blocking backoff.
	var backoff_ms: Array[int] = [50, 100]
	var remove_result := OK
	for attempt in backoff_ms.size() + 1:
		result = DirAccess.rename_absolute(tmp_path, path_to_settings_file)
		remove_result = OK
		if result != OK and FileAccess.file_exists(path_to_settings_file):
			remove_result = DirAccess.remove_absolute(path_to_settings_file)
			result = DirAccess.rename_absolute(tmp_path, path_to_settings_file)
		if result == OK or attempt >= backoff_ms.size():
			break
		_log.w("Settings move attempt %d failed (rename error %d, remove error %d), retrying in %d ms" % [attempt + 1, result, remove_result, backoff_ms[attempt]])
		OS.delay_msec(backoff_ms[attempt])
	if result != OK:
		# Keep the temp file: load_settings() falls back to it.
		_log.e("Error %d (remove error %d), failed to move %s to %s" % [result, remove_result, tmp_path, path_to_settings_file])
		return result
	_log.i("Saved settings to %s" % [path_to_settings_file])
	return OK


## Temp file for save_settings(). Must end in .tres: ResourceSaver picks the
## saver by extension.
func _settings_tmp_filepath() -> String:
	return RSSettings.get_settings_filepath().get_basename() + ".tmp.tres"


## Loads the temp file left by an interrupted save, or returns null.
func _load_settings_tmp() -> RSSettings:
	var tmp_path := _settings_tmp_filepath()
	if not FileAccess.file_exists(tmp_path):
		return null
	# Bypass the resource cache: the tmp file is rewritten on every save, and a
	# cached copy from an earlier load would hide the new contents.
	var loaded = ResourceLoader.load(tmp_path, "", ResourceLoader.CACHE_MODE_IGNORE)
	if loaded is RSSettings:
		_log.w("[load_settings] Recovered settings from %s" % [tmp_path])
		return loaded
	_log.w("[load_settings] Temp settings file is unreadable: %s" % [tmp_path])
	return null


func load_sfx_from_sfx_folder(sfx_name: String) -> AudioStream:
	if audio_cache.has(sfx_name):
		return audio_cache[sfx_name]
	var audio: AudioStream
	if ResourceLoader.exists(RSSettings.LOCAL_RES_FOLDER + sfx_name):
		audio = ResourceLoader.load(RSSettings.LOCAL_RES_FOLDER + sfx_name)
	else:
		var sfx_global_path = RSSettings.get_sfx_path()
		var ext: String = sfx_name.get_extension()
		match ext:
			"ogg": audio = AudioStreamOggVorbis.load_from_file(sfx_global_path + sfx_name)
			"mp3": audio = AudioStreamMP3.load_from_file(sfx_global_path + sfx_name)
		
	audio_cache[sfx_name] = audio
	return audio

var _fart_files: PackedStringArray = [] # cached directory listing
func load_random_fart() -> AudioStream:
	if _fart_files.is_empty():
		var dir := DirAccess.open(RSSettings.LOCAL_RES_FOLDER + "farts/")
		if dir == null:
			push_error("could not open farts folder")
			return null
		for filename in dir.get_files():
			if filename.get_extension().to_lower() in ["ogg", "mp3"]:
				_fart_files.append(filename)
	
	if _fart_files.is_empty():
		return null

	var sfx_name: String = _fart_files[randi() % _fart_files.size()]
	if audio_cache.has(sfx_name):
		return audio_cache[sfx_name]

	var path := RSSettings.LOCAL_RES_FOLDER + "farts/" + sfx_name
	var audio: AudioStream
	match sfx_name.get_extension().to_lower():
		"ogg": audio = AudioStreamOggVorbis.load_from_file(path)
		"mp3": audio = AudioStreamMP3.load_from_file(path)

	audio_cache[sfx_name] = audio
	return audio

func load_texture_from_url(url: String, use_cached := true) -> ImageTexture:
	if use_cached and texture_cache.has(url):
		return texture_cache[url] as ImageTexture
	
	var file_type := url.get_extension().to_lower()
	if not _IMG_SUPPORTED_EXT.has(file_type):
		return null
	
	var request_info: BufferedHTTPClient.RequestData = RS.buffered_http_client.request(
		url,
		HTTPClient.METHOD_GET,
		{},
		""
	)
	var response_info: BufferedHTTPClient.ResponseData = await RS.buffered_http_client.wait_for_request(request_info)
	
	if response_info.result != HTTPRequest.Result.RESULT_SUCCESS:
		_log.e("  Request failed! (%s) | Result code: %d | Response code: %d" % [url, response_info.result, response_info.response_code])
		return null
	
	var image_buffer: PackedByteArray = response_info.response_data
	var tex_image := Image.new()
	match file_type:
		"png": tex_image.load_png_from_buffer(image_buffer)
		"jpeg", "jpg": tex_image.load_jpg_from_buffer(image_buffer)
		"bmp": tex_image.load_bmp_from_buffer(image_buffer)
		"webp": tex_image.load_webp_from_buffer(image_buffer)
		"svg": tex_image.load_svg_from_buffer(image_buffer)
		_:
			_log.e("%s format not recognised." % file_type)
			return null
	
	if tex_image.is_empty():
		_log.w("Image %s is empty" % url)
		return null
	
	var tex := ImageTexture.create_from_image(tex_image)
	texture_cache[url] = tex
	return tex


func load_texture_from_data_folder(texture_file_name: String) -> Texture2D:
	if texture_cache.has(texture_file_name):
		return texture_cache[texture_file_name]
	var tex: Texture2D
	if ResourceLoader.exists(RSSettings.LOCAL_RES_FOLDER + texture_file_name):
		tex = ResourceLoader.load(RSSettings.LOCAL_RES_FOLDER + texture_file_name)
	else:
		var tex_path := RSSettings.get_obj_path() + texture_file_name
		var tex_image := Image.load_from_file(tex_path)
		tex = ImageTexture.create_from_image(tex_image)
	texture_cache[texture_file_name] = tex
	return tex


func load_profile_pic_from_url(url: String, use_cached := true) -> ImageTexture:
	# 1) Try disk cache
	var cache_path := _profile_pic_cache_path(url)
	if use_cached and FileAccess.file_exists(cache_path):
		var tex := _load_texture_from_disk(cache_path)
		if tex:
			if not texture_cache.has(url):
				texture_cache[url] = tex
			return tex
	# 2) Fetch via generic loader (RAM cache unaffected)
	var tex2 := await load_texture_from_url(url, use_cached)
	if tex2 == null:
		return null
	# 3) Save to disk cache (keeps extension from URL)
	_profile_pic_cache_store_original(cache_path, tex2)
	return tex2


#region Helpers
func _profile_pic_cache_path(url: String) -> String:
	# Always cache as PNG regardless of the source URL's extension. The store
	# re-encodes the *decoded* texture, and Image.save_jpg() intermittently fails
	# inside libjpeg-turbo ("Couldn't set jpg quality" -> empty buffer -> FAILED),
	# spamming engine errors for a non-critical cache write. save_png() is lossless,
	# handles any decoded format (including alpha), and 300x300 profile pics make
	# the size difference negligible -- and it routes every store through the
	# reliable "png" arm of _profile_pic_cache_store_original.
	var fname := "%s.png" % url.md5_text()
	return _profile_pic_cache_dir.path_join(fname)


func _profile_pic_cache_store_original(path: String, tex: Texture2D) -> void:
	var dir := path.get_base_dir()
	DirAccess.make_dir_recursive_absolute(dir)
	var img := tex.get_image()
	if img == null or img.is_empty():
		return
	# Save using the extension implied by path
	match path.get_extension().to_lower():
		"png":
			if img.save_png(path + ".tmp") == OK:
				_finalize_tmp(path)
		"jpg", "jpeg":
			var tmp := path + ".tmp"
			# 0..100; pick 90 as a reasonable default
			if img.save_jpg(tmp, 90) == OK:
				_finalize_tmp(path)
		"webp":
			var tmpw := path + ".tmp"
			# lossless=false, quality 0..100
			if img.save_webp(tmpw, false, 90) == OK:
				_finalize_tmp(path)
		"bmp":
			var tmpb := path + ".tmp"
			if img.save_bmp(tmpb) == OK:
				_finalize_tmp(path)
		"svg":
			# We decoded from a raster buffer; saving back to SVG isn't supported.
			# Fallback to PNG next to the intended path.
			var fallback := path.get_basename() + ".png"
			var tmp := fallback + ".tmp"
			if img.save_png(tmp) == OK:
				_finalize_tmp(fallback)
		_:
			var tmpd := path + ".tmp"
			if img.save_png(tmpd) == OK:
				_finalize_tmp(path)


func _finalize_tmp(final_path: String) -> void:
	var tmp := final_path + ".tmp"
	if FileAccess.file_exists(final_path):
		DirAccess.remove_absolute(final_path)
	DirAccess.rename_absolute(tmp, final_path)


func _load_texture_from_disk(path: String) -> ImageTexture:
	var img := Image.load_from_file(path)
	if img.is_empty():
		return null
	return ImageTexture.create_from_image(img)
#endregion
