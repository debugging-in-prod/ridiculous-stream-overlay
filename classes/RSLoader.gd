extends Node
class_name RSLoader

const _IMG_SUPPORTED_EXT := ["png", "jpeg", "jpg", "bmp", "webp", "svg"]

var HOST_PARSER = RegEx.create_from_string("(https://.*?)/")
static var _log: TwitchLogger = TwitchLogger.new(&"RSLoader")

var texture_cache: Dictionary[String, Texture2D] = {}
var audio_cache: Dictionary[String, AudioStream] = {}
var _profile_pic_cache_dir: String:
	get: return RSSettings.get_profile_pics_path()

## Settings save block. While the reason is set, save_settings() refuses to
## write settings.tres, so a session that could not read the user's settings
## never overwrites them with defaults. Set by RSMain.load_settings() at boot
## (block_settings_save / quarantine_unreadable_settings) and kept until restart.
var settings_save_block_reason: String = ""
## True once quarantine_unreadable_settings() ran (settings.tres unreadable).
var settings_quarantined: bool = false
## Backup copy of an unreadable settings.tres ("" if none could be written).
var settings_backup_path: String = ""
## Saves refused because of the block (read by the config window and tests).
var settings_saves_refused: int = 0
## Saves that wrote the temp file and moved it over settings.tres (tests).
var settings_saves_ok: int = 0
## True when the last load_settings() found settings.tres but could not use it
## and fell back to p_default (no usable settings.tmp.tres either).
var last_load_unreadable: bool = false
## True when the last load_settings() found settings.tres cut off (it loads,
## but holds RSSettings' begin marker without the end marker, see
## RSSettings.is_cut_off). Handled like an unreadable file.
var last_load_cut_off: bool = false
## The file the last load_settings() returned settings from (settings.tres or
## settings.tmp.tres), "" when it returned p_default.
var last_loaded_path: String = ""
## True once quarantine_unreadable_settings() ran for a cut-off settings.tres.
var settings_cut_off: bool = false
## Copy of settings.tres kept before renamed keys are saved under their new
## names (backup_settings_before_migration), "" if none was needed or made.
var settings_migration_backup_path: String = ""
## True when that copy could not be written: saving is blocked this session.
var settings_migration_backup_failed: bool = false
## True when the last load_settings() found settings.tres but could not use it
## (unreadable, not an RSSettings, or cut off), whether or not a usable
## settings.tmp.tres was loaded instead.
var last_load_main_unusable: bool = false
## Copy of an unusable settings.tres kept when the settings were recovered from
## settings.tmp.tres instead (backup_unusable_settings_before_recovery), "" if
## none was needed or made.
var settings_recovery_backup_path: String = ""
## True when that copy could not be written: saving is blocked this session.
var settings_recovery_backup_failed: bool = false
## Test seam (smoke settings_recovery_backup): makes the next backup copy
## fail halfway, leaving a partial file for the cleanup to remove.
var backup_copy_fail_for_test: bool = false


func load_settings(p_default: RSSettings = null) -> RSSettings:
	var path_to_settings_file := RSSettings.get_settings_filepath()
	last_load_unreadable = false
	last_load_cut_off = false
	last_load_main_unusable = false
	last_loaded_path = ""
	if FileAccess.file_exists(path_to_settings_file):
		# settings.tres always wins when it loads. A leftover settings.tmp.tres
		# (a save whose write or final move failed, see save_settings) is used
		# only when the main file fails to load: the tmp may be truncated, and
		# Godot's text loader accepts a file cut off between properties, so the
		# missing fields (tokens, client id/secret) would silently become
		# defaults and the next save would write them over the main file.
		# A cut-off main file (RSSettings.is_cut_off: only files saved since the
		# end markers exist can be told apart from an older, shorter file) is
		# handled like an unreadable one.
		var loaded_settings = ResourceLoader.load(path_to_settings_file)
		if loaded_settings == null:
			_log.w("[load_settings] Failed to load settings or was null: %s" % [path_to_settings_file])
			last_load_main_unusable = true
			var from_tmp := _load_settings_tmp()
			last_load_unreadable = from_tmp == null
			return from_tmp if from_tmp != null else p_default
		if loaded_settings is RSSettings and (loaded_settings as RSSettings).is_cut_off():
			_log.e("[load_settings] %s is incomplete: it ends before its last line (%s), so it was cut off; not using it" % [
				path_to_settings_file, RSSettings.FILE_END_KEY])
			last_load_cut_off = true
			last_load_main_unusable = true
			var tmp_for_cut := _load_settings_tmp()
			last_load_unreadable = tmp_for_cut == null
			return tmp_for_cut if tmp_for_cut != null else p_default
		if loaded_settings is RSSettings:
			last_loaded_path = path_to_settings_file
			return loaded_settings
		_log.e("[load_settings] Expected RSSettings but found %s at %s" % [RSUtl.get_type_string(loaded_settings), path_to_settings_file])
		last_load_main_unusable = true
		var tmp_settings := _load_settings_tmp()
		last_load_unreadable = tmp_settings == null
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
	if is_settings_save_blocked():
		# One line per attempt: callers save once per debounce burst, close
		# request or quit, never in a loop.
		settings_saves_refused += 1
		var msg := "Settings not saved: %s. %s was not changed." % [settings_save_block_reason, path_to_settings_file]
		_log.e(msg)
		push_error(msg)
		return ERR_LOCKED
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
		# Keep the temp file: load_settings() falls back to it if settings.tres
		# is missing (the Windows remove succeeded) or unreadable.
		_log.e("Error %d (remove error %d), failed to move %s to %s" % [result, remove_result, tmp_path, path_to_settings_file])
		return result
	settings_saves_ok += 1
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
	if loaded is RSSettings and (loaded as RSSettings).is_cut_off():
		_log.w("[load_settings] Temp settings file is incomplete (cut off): %s" % [tmp_path])
		return null
	if loaded is RSSettings:
		_log.w("[load_settings] Recovered settings from %s" % [tmp_path])
		last_loaded_path = tmp_path
		return loaded
	_log.w("[load_settings] Temp settings file is unreadable: %s" % [tmp_path])
	return null


func is_settings_save_blocked() -> bool:
	return not settings_save_block_reason.is_empty()


## Makes every later save_settings() refuse to write this session. Reasons from
## several calls are joined.
func block_settings_save(reason: String) -> void:
	if settings_save_block_reason.is_empty():
		settings_save_block_reason = reason
	else:
		settings_save_block_reason += "; " + reason
	var msg := "Settings saving is blocked for this session: %s" % reason
	_log.e(msg)
	push_error(msg)


## For a settings.tres that exists but could not be read (last_load_unreadable):
## leaves the file untouched, copies it next to itself and blocks saving, so the
## defaults now in memory never replace the user's settings.
## A cut-off settings.tres (last_load_cut_off) is handled the same way, with
## settings_cut_off set so the warning can say so.
func quarantine_unreadable_settings() -> void:
	var path := RSSettings.get_settings_filepath()
	settings_quarantined = true
	settings_cut_off = last_load_cut_off
	var problem := "is incomplete (cut off)" if settings_cut_off else "could not be read"
	settings_backup_path = _backup_unreadable_settings(path)
	if settings_backup_path.is_empty():
		block_settings_save("%s %s (no backup copy could be written)" % [path, problem])
	else:
		block_settings_save("%s %s (backup copy: %s)" % [path, problem, settings_backup_path])


## For settings loaded with renamed keys (RSSettings.migrated_keys not empty),
## before the save that writes them under their new names: a verified copy of
## the file they were loaded from (last_loaded_path), as
## "<file>.pre-migration-<YYYYMMDDTHHMMSSZ>", next to it. Never replaces an
## existing file; an identical earlier copy is reused, so relaunching before
## the migration was saved doesn't pile up copies. Returns true when the copy
## exists. When it can't be written, nothing may rewrite the file: saving is
## blocked for the session (settings_migration_backup_failed, the config window
## warns) and the file keeps its old keys, which still load (migrated in memory
## again) on the next start.
func backup_settings_before_migration() -> bool:
	if last_loaded_path.is_empty():
		return true # nothing on disk to keep
	settings_migration_backup_path = _backup_settings_copy(last_loaded_path, "pre-migration")
	if not settings_migration_backup_path.is_empty():
		_log.i("Settings: kept a copy of %s before saving renamed keys: %s" % [last_loaded_path, settings_migration_backup_path])
		return true
	settings_migration_backup_failed = true
	block_settings_save("no backup copy of %s could be written before saving its renamed keys under their new names" % last_loaded_path)
	return false


## For settings recovered from settings.tmp.tres because settings.tres exists
## but could not be used (last_load_main_unusable without
## last_load_unreadable: unreadable, not an RSSettings, or cut off): a verified
## copy of that settings.tres as "<file>.unreadable-<YYYYMMDDTHHMMSSZ>" (as
## quarantine_unreadable_settings makes), kept before any save replaces it with
## the recovered settings. When the copy can't be written, nothing may rewrite
## the file: saving is blocked for the session (settings_recovery_backup_failed,
## the config window warns), as for backup_settings_before_migration. `path`:
## the settings file (default: settings.tres; the smoke test passes a temp
## file). Returns true when the copy exists.
func backup_unusable_settings_before_recovery(path: String = "") -> bool:
	if path.is_empty():
		path = RSSettings.get_settings_filepath()
	if not FileAccess.file_exists(path):
		return true # nothing on disk to keep
	settings_recovery_backup_path = _backup_unreadable_settings(path)
	if not settings_recovery_backup_path.is_empty():
		_log.w("Settings: %s %s; using the recovered settings, a copy of it was kept: %s" % [
			path, "is incomplete (cut off)" if last_load_cut_off else "could not be used", settings_recovery_backup_path])
		return true
	settings_recovery_backup_failed = true
	block_settings_save("%s %s and no backup copy of it could be written before replacing it with the settings recovered from %s" % [
		path, "is incomplete (cut off)" if last_load_cut_off else "could not be used", _settings_tmp_filepath().get_file()])
	return false


## Byte copy of an unreadable `path` as "<path>.unreadable-<YYYYMMDDTHHMMSSZ>"
## (_backup_settings_copy).
func _backup_unreadable_settings(path: String) -> String:
	return _backup_settings_copy(path, "unreadable")


## Byte copy of `path` as "<path>.<tag>-<YYYYMMDDTHHMMSSZ>" (UTC, no colons so
## the name is valid on Windows). Never replaces an existing file. An earlier
## "<path>.<tag>-*" backup with the same bytes is reused, so relaunching with
## the same file doesn't pile up copies. Returns the backup path, or "" if no
## verified copy could be written.
## Never leaves a partial backup: the bytes go to "<path>.partial-<tag>-<stamp>"
## first (a name the reuse scan above never matches), are verified, then the
## file is renamed to the backup name (the destination never exists, so the
## rename works on Windows too). A failed or short copy is removed; partial
## files of ours left by an earlier crash are removed first.
func _backup_settings_copy(path: String, tag: String) -> String:
	var original := FileAccess.get_file_as_bytes(path)
	if FileAccess.get_open_error() != OK:
		return ""
	var dir := path.get_base_dir()
	var prefix := "%s.%s-" % [path.get_file(), tag]
	var da := DirAccess.open(dir)
	if da != null:
		for f: String in da.get_files():
			if f.begins_with(prefix) and FileAccess.get_file_as_bytes(dir.path_join(f)) == original:
				return dir.path_join(f)
	var t := Time.get_datetime_dict_from_system(true)
	var stamp := "%04d%02d%02dT%02d%02d%02dZ" % [t["year"], t["month"], t["day"], t["hour"], t["minute"], t["second"]]
	var backup := "%s.%s-%s" % [path, tag, stamp]
	var n := 1
	while FileAccess.file_exists(backup):
		backup = "%s.%s-%s-%d" % [path, tag, stamp, n]
		n += 1
	var partial_prefix := "%s.partial-%s-" % [path.get_file(), tag]
	if da != null:
		for f: String in da.get_files():
			if f.begins_with(partial_prefix):
				DirAccess.remove_absolute(dir.path_join(f)) # ours, from an earlier crash
	var partial := dir.path_join("%s%s" % [partial_prefix, stamp])
	n = 1
	while FileAccess.file_exists(partial):
		partial = dir.path_join("%s%s-%d" % [partial_prefix, stamp, n])
		n += 1
	var err := _copy_for_backup(path, partial, original)
	if err != OK or FileAccess.get_file_as_bytes(partial) != original:
		_remove_partial_backup(partial)
		return ""
	if DirAccess.rename_absolute(partial, backup) != OK:
		_remove_partial_backup(partial)
		return ""
	if FileAccess.get_file_as_bytes(backup) != original:
		DirAccess.remove_absolute(backup) # our own copy, never the original
		return ""
	return backup


# The byte copy behind _backup_settings_copy. backup_copy_fail_for_test (one
# shot) writes half the bytes and fails, like a copy cut short.
func _copy_for_backup(from: String, to: String, original: PackedByteArray) -> Error:
	if backup_copy_fail_for_test:
		backup_copy_fail_for_test = false
		var f := FileAccess.open(to, FileAccess.WRITE)
		if f != null:
			f.store_buffer(original.slice(0, int(original.size() * 0.5)))
			f.close()
		return ERR_FILE_CANT_WRITE
	return DirAccess.copy_absolute(from, to)


# Removes our partial backup file, if it was created.
func _remove_partial_backup(partial: String) -> void:
	if FileAccess.file_exists(partial):
		DirAccess.remove_absolute(partial)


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
