## Local custom media store and loader (M5): sounds and videos the streamer
## adds. Files are copied into the media folder on this PC and played from
## there; nothing is ever uploaded or hosted (CLAUDE.md, ROADMAP.md section 1).
##
## Media folder: `custom_media/` inside the data folder (RSSettings.data_dir,
## the same folder settings.tres is in; root_for_data_dir). Without a custom
## data folder in settings.ini that is user://custom_media/ (DEFAULT_ROOT), as
## before. RSMain calls use_data_dir() after loading the settings, then
## start_migration(), which moves files left in user://custom_media/ by older
## versions into the data folder in the background (see "Migration" below).
## Until a file has moved it is read from the old folder (legacy_root, checked
## first by absolute_path), so every entry keeps playing during and after a
## partial move.
##
## Copies never freeze the window: the config drawer uses import_file_async
## (the copy runs on a Thread, the registry is updated back on the main
## thread), and the migration runs on the same Thread. One job at a time
## (is_busy); imports are refused with code busy while one runs. Every copy is
## written to "<name>.part", flushed, compared byte for byte with its source and
## only then renamed into place (_copy_verified), so a ".part" file is never a
## registry entry (is_safe_file_name refuses it) and is never played. Quitting
## mid-copy (shutdown(), called from RSMain._exit_tree) cancels the copy, removes
## the ".part" and any copy not yet in the registry; a ".part" left by a crash
## or kill is removed at the next migration or import.
##
## The registry lives in RSSettings.custom_media_entries, one Dictionary per
## file: {"id", "name", "kind" ("audio" | "video"), "file"}. "file" is a bare
## file name inside the media folder, generated here (lower case, [a-z0-9_-]
## plus a supported extension), so a stored entry can never point outside it:
## every read, load and remove goes through is_safe_file_name() and
## absolute_path(), which refuse "..", separators, drive letters and absolute
## paths, whatever settings.tres holds.
##
## Formats are the ones Godot 4.6 plays without add-ons: .wav, .ogg (Vorbis)
## and .mp3 audio, and .ogv (Ogg Theora) video. Anything else is refused with
## the ffmpeg command that converts it (UNSUPPORTED_HINT). Imports are refused
## until RSSettings.custom_media_copyright_agreed is true.
##
## Import check depth (#77 low): audio is decoded at import (load_audio_file
## must return a stream with a length > 0); video is only header-checked (an
## Ogg page with a Theora identification header, header_problem). Godot 4.6
## decodes Theora frames only inside a VideoStreamPlayer that is in the tree
## and playing, which import_file (synchronous, no scene) can't do. So a .ogv
## with a good header and damaged frames is accepted here, and the runtime
## player (RSCustomMediaPlayer.gd) is what notices it: it hides and frees the
## video cleanly when it doesn't start playing, with no error.
##
## Saving (#77 low): after an import or remove the registry is saved through
## `persist` (RS.save_settings). When that returns an Error the change is
## rolled back in memory (import: the copy is deleted; remove: the file is
## kept) and the result is {ok: false, code: save_failed}, so a caller never
## sees ok: true for a change that is not on disk.
##
## No class_name on purpose (RSBoot's class cache check stays untouched):
##   const RSCustomMedia := preload("res://classes/RSCustomMedia.gd")
##   var store := RSCustomMedia.new()          # bound to RS.settings
##   var r := store.import_file("C:/Users/me/Music/honk.ogg", "Honk")
##   if r.ok: var stream := store.load_stream(r.entry.id)
## RS.custom_media is one bound to RS.settings that saves through
## RS.save_settings() after every change (RSMain).
##
## Migration (old user://custom_media/ -> <data_dir>/custom_media/; only when a
## custom data folder is set, otherwise both are the same folder). Runs only
## when the old folder holds media files, so nothing is created at launch
## otherwise. Never loses or overwrites a file (_migrate_files):
## - each file is copied with _copy_verified (temp name, byte compare, rename
##   into place; never renamed onto an existing file) and its source deleted
##   only after that;
## - a file of the same name and same bytes already in the new folder (an
##   earlier run that was interrupted after the copy): the source is deleted;
## - a file of the same name with other bytes: both are kept. The old one is
##   copied under a free name (stem_2.ext, ...; a copy with the same bytes left
##   by an earlier run is reused), registry entries that used the old name are
##   renamed to it and saved, and only after a good save is the old file
##   deleted (a failed save rolls the entries back and keeps the old file and
##   the copy; the next run reuses that copy);
## - a file that can't be read or copied (disk full, permissions) stays where it
##   is and keeps playing from there; the next start tries again;
## - leftover ".part" files from an interrupted copy are removed first;
## - a new folder that can't be created or written (checked first, without
##   engine errors: _make_dir_quiet), or that turns out to be the old folder
##   itself (a symlink; checked with a probe file), means: log it and keep
##   using the old folder;
## - repeated runs are no-ops once the old folder holds no media; the empty old
##   folder is removed. Other files in it are never touched.
## Not run while settings can't be saved this session (RSMain), since a renamed
## entry must be saved before its old file goes.
##
## Works the same on Windows and Linux: paths go through
## ProjectSettings.globalize_path, file names are compared in lower case
## (Windows file names are case-insensitive) and Windows reserved device names
## (CON, NUL, COM1, ...) are never generated.
extends RefCounted

## Where imported files live without a custom data folder (user data dir, never
## the repo or the export). Also the folder older versions always used, i.e.
## the source of the migration (LEGACY_ROOT).
const DEFAULT_ROOT := "user://custom_media/"
const LEGACY_ROOT := DEFAULT_ROOT
## Media folder name inside RSSettings.data_dir.
const FOLDER_NAME := "custom_media"
## Suffix of a copy being written (never a valid media name).
const PART_SUFFIX := ".part"
## Bytes per read/write step of a copy (the cancel flag is checked between).
const COPY_CHUNK_BYTES := 1024 * 1024
## migration_state values.
const MIGRATION_NONE := "none"         # nothing to move (or not checked yet)
const MIGRATION_RUNNING := "running"
const MIGRATION_DONE := "done"         # the old folder holds no media any more
const MIGRATION_PARTIAL := "partial"   # some files stay in the old folder (retried next start)
const MIGRATION_FALLBACK := "fallback" # new folder unusable or same as the old: old folder kept
const JOB_IMPORT := "import"
const JOB_MIGRATE := "migrate"
const KIND_AUDIO := "audio"
const KIND_VIDEO := "video"
## Extension (lower case) -> kind. Only formats Godot 4.6 plays natively.
const SUPPORTED := {
	"wav": KIND_AUDIO,
	"ogg": KIND_AUDIO,
	"mp3": KIND_AUDIO,
	"ogv": KIND_VIDEO,
}
## Shown with every refused extension: the exact command from ROADMAP.md M5.
const FFMPEG_OGV_COMMAND := "ffmpeg -i input.mp4 -q:v 6 -q:a 6 -g:v 64 output.ogv"
## Audio formats people commonly have; the error adds an audio command for them.
const KNOWN_AUDIO_EXTENSIONS := ["flac", "m4a", "aac", "opus", "wma", "aif", "aiff", "amr"]
const FFMPEG_OGG_COMMAND := "ffmpeg -i input.flac -q:a 6 output.ogg"
## Size caps per kind (bytes). Large enough for a 1080p30 clip or a long song,
## small enough that a wrong pick (a whole movie) is refused up front.
const MAX_AUDIO_BYTES := 100 * 1024 * 1024
const MAX_VIDEO_BYTES := 1024 * 1024 * 1024
const MAX_NAME_LENGTH := 64
const MAX_STEM_LENGTH := 48
## Bytes read for the format check (Ogg BOS pages fit easily).
const HEADER_BYTES := 64 * 1024
const WINDOWS_RESERVED := ["con", "prn", "aux", "nul",
	"com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9",
	"lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9"]

## Error codes in a result's "code" (the "error" text is for people).
const E_NOT_AGREED := &"not_agreed"
const E_UNSUPPORTED := &"unsupported_extension"
const E_BAD_PATH := &"bad_path"
const E_MISSING := &"missing"
const E_EMPTY := &"empty"
const E_TOO_LARGE := &"too_large"
const E_BAD_HEADER := &"bad_header"
const E_COPY_FAILED := &"copy_failed"
const E_DECODE_FAILED := &"decode_failed"
const E_NOT_FOUND := &"not_found"
const E_BAD_ENTRY := &"bad_entry"
## `persist` (RS.save_settings) returned an Error; the change was rolled back.
const E_SAVE_FAILED := &"save_failed"
## A copy or the migration is running (is_busy); try again when it is done.
const E_BUSY := &"busy"

## Settings holding the agreement flag and the registry. Null = RS.settings at
## call time (RS replaces its settings object when it loads them).
var settings: RSSettings
## Media folder: new imports go here. Tests use a throwaway one; the app sets
## it from RSSettings.data_dir (use_data_dir), DEFAULT_ROOT without a custom
## data folder.
var root: String = DEFAULT_ROOT
## The old media folder still being moved from, or "" (none). Read first by
## absolute_path, so a file that has not moved yet still plays; new names never
## clash with a file in it (_unique_file_name). Cleared once it holds no media.
var legacy_root: String = ""
## Called with no arguments after the registry changed (import, remove), so the
## owner can save it. RS.custom_media calls RS.save_settings(). May return an
## Error: anything but OK (or null / no return value) counts as a failed save
## and rolls the change back (see the top of this file).
var persist: Callable
## See the MIGRATION_* constants.
var migration_state: String = MIGRATION_NONE
## The last migration result (_migrate_files + _apply_migration; for logs/tests).
var last_migration: Dictionary = {}
## Tests only: make every copy fail with ERR_FILE_CANT_WRITE once this many
## bytes are written (-1 = off), as a full disk would; and slow copies down
## (microseconds per chunk, chunk size) so a test can quit mid-copy.
var copy_fault_after_bytes: int = -1
var copy_chunk_delay_usec: int = 0
var copy_chunk_bytes: int = COPY_CHUNK_BYTES

## Emitted when a background job (import copy, migration) starts or ends.
signal busy_changed(busy: bool)
## import_file_async's result (one import at a time).
signal import_finished(result: Dictionary)
## A background migration was applied (its result, see _apply_migration).
signal migration_finished(result: Dictionary)

# Background job: one Thread at a time; _job_kind JOB_IMPORT / JOB_MIGRATE.
var _thread: Thread
var _job_kind: String = ""
var _job_plan: Dictionary = {}
var _job_serial: int = 0
# Shared with the worker (an Array is passed by reference): [cancel requested].
var _cancel: Array = [false]

static var _log: TwitchLogger = TwitchLogger.new(&"RSCustomMedia")


func _init(p_settings: RSSettings = null, p_root: String = DEFAULT_ROOT, p_persist: Callable = Callable()) -> void:
	settings = p_settings
	root = p_root
	persist = p_persist


# ============================ media folder ====================================
## The media folder for data folder `p_data_dir` (RSSettings.data_dir):
## DEFAULT_ROOT when it is blank or the user data dir itself (no custom data
## folder: same place as always), else <p_data_dir>/custom_media.
static func root_for_data_dir(p_data_dir: String) -> String:
	var dd := p_data_dir.strip_edges()
	if dd.is_empty() or same_path(dd, OS.get_user_data_dir()):
		return DEFAULT_ROOT
	return dd.path_join(FOLDER_NAME)


## Points the store at the data folder's media folder (RSMain, after the
## settings are loaded). With a custom data folder the old user://custom_media/
## becomes legacy_root (read first until start_migration has emptied it).
## Creates nothing.
func use_data_dir(p_data_dir: String) -> void:
	root = root_for_data_dir(p_data_dir)
	legacy_root = "" if same_path(root, LEGACY_ROOT) else LEGACY_ROOT
	migration_state = MIGRATION_NONE


## True when `a` and `b` name the same folder by path (user:// globalized,
## "\" as "/", "." / ".." resolved, no trailing "/"; case-insensitive on
## Windows). Symlinks are not resolved: _migrate_files probes for those.
static func same_path(a: String, b: String) -> bool:
	return _norm_path(a) == _norm_path(b)


static func _norm_path(p: String) -> String:
	var g := ProjectSettings.globalize_path(p.strip_edges()).replace("\\", "/").simplify_path()
	while g.length() > 1 and g.ends_with("/") and not g.ends_with(":/"):
		g = g.trim_suffix("/")
	return g.to_lower() if OS.get_name() == "Windows" else g


## True while a copy or the migration runs in the background.
func is_busy() -> bool:
	return _thread != null


## "import", "migrate" or "" (nothing running).
func busy_job() -> String:
	return _job_kind if _thread != null else ""


# ============================ registry ========================================
func _settings() -> RSSettings:
	return settings if settings != null else RS.settings


## Copies of the stored entries (all of them, malformed ones included, so a UI
## can offer to remove them; validate_entry() says what is wrong).
func list_entries() -> Array[Dictionary]:
	var out: Array[Dictionary] = []
	for e: Dictionary in _settings().custom_media_entries:
		out.append(e.duplicate())
	return out


## The first stored entry whose display name is exactly `media_name`
## (case-sensitive, like channel-point reward titles), a copy, or {}.
func find_entry_by_name(media_name: String) -> Dictionary:
	if media_name.is_empty():
		return {}
	for e: Dictionary in _settings().custom_media_entries:
		if str(e.get("name", "")) == media_name:
			return e.duplicate()
	return {}


## The stored entry with this id (a copy), or {}.
func find_entry(id: String) -> Dictionary:
	if id.is_empty():
		return {}
	for e: Dictionary in _settings().custom_media_entries:
		if str(e.get("id", "")) == id:
			return e.duplicate()
	return {}


## Why `entry` can't be played, or "" when it can: well-formed, a safe file
## name whose extension matches its kind, and the file is in the media folder
## and not empty.
func validate_entry(entry: Dictionary) -> String:
	var shape := entry_shape_problem(entry)
	if not shape.is_empty():
		return shape
	var path := absolute_path(entry)
	if not FileAccess.file_exists(path):
		return "the file is missing from the media folder"
	if _file_size(path) <= 0:
		return "the file is empty"
	return ""


## Why `entry` is malformed, or "" (no file access).
static func entry_shape_problem(entry: Dictionary) -> String:
	for key: String in ["id", "name", "kind", "file"]:
		if not entry.has(key) or not (entry[key] is String or entry[key] is StringName):
			return "missing or invalid '%s'" % key
	if str(entry["id"]).is_empty():
		return "empty id"
	var file := str(entry["file"])
	if not is_safe_file_name(file):
		return "unsafe file name"
	var kind := str(entry["kind"])
	if SUPPORTED.get(file.get_extension(), "") != kind:
		return "kind '%s' does not match the file type" % kind
	return ""


## True for a bare file name this store could have generated: lower-case
## [a-z0-9_-] stem, a supported extension, no separators, no "..", no drive
## letter, not absolute, not a Windows reserved device name.
static func is_safe_file_name(file: String) -> bool:
	if file.is_empty() or file.length() > MAX_STEM_LENGTH + 16:
		return false
	if file.contains("/") or file.contains("\\") or file.contains(":") or file.contains(".."):
		return false
	if file.is_absolute_path() or file != file.get_file():
		return false
	var ext := file.get_extension()
	if not SUPPORTED.has(ext):
		return false
	var stem := file.get_basename()
	if stem.is_empty() or stem.to_lower() in WINDOWS_RESERVED:
		return false
	for c: String in stem:
		if not ((c >= "a" and c <= "z") or (c >= "0" and c <= "9") or c == "_" or c == "-"):
			return false
	return true


## Full path of the entry's file, or "" when its file name is not safe. While
## the old media folder still holds the file (legacy_root, not moved yet) that
## copy is used; otherwise the one in the media folder.
func absolute_path(entry: Dictionary) -> String:
	var file := str(entry.get("file", ""))
	if not is_safe_file_name(file):
		return ""
	if not legacy_root.is_empty():
		var old := _dir_path(legacy_root).path_join(file)
		if FileAccess.file_exists(old):
			return old
	return _root_dir().path_join(file)


func _root_dir() -> String:
	return _dir_path(root)


static func _dir_path(dir: String) -> String:
	if dir.ends_with("/") and not dir.ends_with("://") and dir.length() > 1:
		return dir.trim_suffix("/")
	return dir


# ============================== import ========================================
## Copies the file at `source_path` (an absolute path, as a file dialog gives;
## user:// and res:// work too) into the media folder and adds an entry.
## Returns {"ok": bool, "code": StringName, "error": String, "entry": Dictionary}.
## Refused (nothing copied, registry unchanged) when: the copyright agreement
## is not confirmed, the extension is not .wav/.ogg/.mp3/.ogv, the path is
## relative or contains "..", the file is missing, empty, too large, or does
## not look like its extension says, Godot can't decode the copy (audio;
## video is header-checked only, see the top of this file), or saving the
## registry fails (code save_failed: the copy is deleted again, the registry is
## as before), or a background job runs (code busy).
## Synchronous: the copy runs on the calling thread (tests, scripts). The config
## window uses import_file_async, which doesn't block the window.
func import_file(source_path: String, display_name: String = "") -> Dictionary:
	if is_busy():
		return _busy_result()
	var plan := _prepare_import(source_path, display_name)
	if not plan.ok:
		return plan
	var err := _copy_verified(plan.src_abs, plan.dest_abs, _cancel, copy_fault_after_bytes, copy_chunk_bytes, copy_chunk_delay_usec)
	return _finish_import(plan, err)


## import_file without blocking the window: the checks run now, the copy on a
## background Thread, and the registry update and save back on the main thread.
## A coroutine: `var r: Dictionary = await store.import_file_async(path, name)`
## gives the same result as import_file. busy_changed fires when the copy
## starts and ends; while it runs further imports are refused (code busy).
## Quitting mid-copy (shutdown) removes the partial copy; nothing is added.
func import_file_async(source_path: String, display_name: String = "") -> Dictionary:
	if is_busy():
		return _busy_result()
	var plan := _prepare_import(source_path, display_name)
	if not plan.ok:
		return plan
	_job_serial += 1
	plan["job"] = _job_serial
	if not _start_job(JOB_IMPORT, plan, _import_worker.bind(plan)):
		# No thread: copy here instead (still correct, only not in the background).
		var err := _copy_verified(plan.src_abs, plan.dest_abs, _cancel, copy_fault_after_bytes, copy_chunk_bytes, copy_chunk_delay_usec)
		return _finish_import(plan, err)
	var result: Dictionary = await import_finished
	return result


func _busy_result() -> Dictionary:
	var what := "Your media is being moved into the data folder" if _job_kind == JOB_MIGRATE else "Another file is still being copied"
	return _fail(E_BUSY, "%s; try again in a moment." % what)


# Worker thread: the copy only (no registry, no settings, no nodes).
func _import_worker(plan: Dictionary) -> void:
	var err := _copy_verified(plan.src_abs, plan.dest_abs, _cancel, copy_fault_after_bytes, copy_chunk_bytes, copy_chunk_delay_usec)
	_on_import_copied.call_deferred(plan, err)


# Main thread, after the worker's copy.
func _on_import_copied(plan: Dictionary, err: Error) -> void:
	if _thread == null or _job_kind != JOB_IMPORT or int(_job_plan.get("job", -1)) != int(plan.get("job", -2)):
		return # shut down (or superseded) meanwhile: shutdown() cleaned up
	_end_job()
	var result := _finish_import(plan, err)
	busy_changed.emit(false)
	import_finished.emit(result)


# The checks before a copy (main thread). {ok: false, ...} on refusal, else the
# plan: {ok: true, src, src_abs, dest, dest_abs, file, ext, kind, size, name}.
func _prepare_import(source_path: String, display_name: String) -> Dictionary:
	if not _settings().custom_media_copyright_agreed:
		return _fail(E_NOT_AGREED, "Confirm that you own this media or have permission to use it (the copyright agreement) before adding it.")
	var src := source_path.strip_edges()
	var ext := src.get_extension().to_lower()
	if not SUPPORTED.has(ext):
		return _fail(E_UNSUPPORTED, unsupported_message(ext))
	if src.is_empty() or not _is_absolute_source(src) or _has_parent_segment(src):
		return _fail(E_BAD_PATH, "Pick the file with its full path (no relative paths or '..'): %s" % src.get_file())
	if not FileAccess.file_exists(src):
		return _fail(E_MISSING, "The file was not found: %s" % src.get_file())
	var size := _file_size(src)
	if size <= 0:
		return _fail(E_EMPTY, "The file is empty: %s" % src.get_file())
	var kind: String = SUPPORTED[ext]
	var cap: int = MAX_VIDEO_BYTES if kind == KIND_VIDEO else MAX_AUDIO_BYTES
	if size > cap:
		return _fail(E_TOO_LARGE, "The file is too large (%d MB, at most %d MB for %s): %s" % [
			size / (1024 * 1024), cap / (1024 * 1024), kind, src.get_file()])
	var bad_header := header_problem(src, ext)
	if not bad_header.is_empty():
		return _fail(E_BAD_HEADER, "%s: %s" % [src.get_file(), bad_header])

	var mk := _ensure_root()
	if mk != OK:
		return _fail(E_COPY_FAILED, "Could not create the media folder (error %d)." % mk)
	var dir := _root_dir()
	_remove_part_files(dir)
	var file := _unique_file_name(sanitize_stem(src.get_file().get_basename()), ext)
	var dest := dir.path_join(file)
	return {
		"ok": true, "code": &"", "error": "", "entry": {},
		"src": src, "src_abs": ProjectSettings.globalize_path(src),
		"dest": dest, "dest_abs": ProjectSettings.globalize_path(dest),
		"file": file, "ext": ext, "kind": kind, "size": size,
		"name": sanitize_display_name(display_name if not display_name.strip_edges().is_empty() else src.get_file().get_basename()),
	}


## Creates the media folder when missing. With a custom data folder that can't
## be created (or written), falls back to the old folder (legacy_root) for good
## this session, logged, instead of failing the import.
func _ensure_root() -> Error:
	var abs_dir := ProjectSettings.globalize_path(_root_dir())
	var err := _make_dir_quiet(abs_dir)
	if err == OK and not _dir_writable(abs_dir):
		err = ERR_FILE_CANT_WRITE
	if err == OK or legacy_root.is_empty():
		return err
	_log.w("Custom media: the media folder in the data folder can't be used (error %d); using the old folder %s" % [err, LEGACY_ROOT])
	root = legacy_root
	legacy_root = ""
	migration_state = MIGRATION_FALLBACK
	return _make_dir_quiet(ProjectSettings.globalize_path(_root_dir()))


# After the copy (main thread): decode check, registry update and save.
func _finish_import(plan: Dictionary, err: Error) -> Dictionary:
	var src: String = plan.src
	var dest: String = plan.dest
	if err != OK:
		_remove_file(dest + PART_SUFFIX)
		var why := "the copy was cancelled" if err == ERR_SKIP else "error %d" % err
		return _fail(E_COPY_FAILED, "Could not copy the file into the media folder (%s): %s" % [why, src.get_file()])
	if _file_size(dest) != int(plan.size):
		_remove_file(dest)
		return _fail(E_COPY_FAILED, "Could not copy the file into the media folder (size mismatch): %s" % src.get_file())
	if load_path(dest) == null:
		_remove_file(dest)
		return _fail(E_DECODE_FAILED, "Godot could not play this file; it may be damaged or use an unusual encoding: %s" % src.get_file())

	var file: String = plan.file
	var kind: String = plan.kind
	var entry := {
		"id": _new_id(),
		"name": str(plan.name),
		"kind": kind,
		"file": file,
	}
	var before: Array[Dictionary] = _settings().custom_media_entries
	var entries: Array[Dictionary] = before.duplicate()
	entries.append(entry)
	_settings().custom_media_entries = entries
	var save_err := _persist()
	if save_err != OK:
		# Not on disk: undo in memory and drop the copy, so a later good save
		# can't write an entry the user was told failed.
		_settings().custom_media_entries = before
		_remove_file(dest)
		_log.w("Custom media: settings could not be saved (error %d); '%s' was not added" % [save_err, file])
		return _fail(E_SAVE_FAILED, "The settings could not be saved (error %d), so %s was not added. Try again; if it keeps failing, check the warning at the top of this window." % [save_err, src.get_file()])
	_log.i("Custom media: added %s '%s'" % [kind, file])
	return {"ok": true, "code": &"", "error": "", "entry": entry.duplicate()}


## The refusal text for extension `ext`: what Godot plays and the ffmpeg
## command that converts video to .ogv (plus one for audio formats).
static func unsupported_message(ext: String) -> String:
	var what := ("'.%s' files" % ext) if not ext.is_empty() else "Files without an extension"
	var msg := "%s can't be added. The overlay plays .wav, .ogg and .mp3 sounds and .ogv (Ogg Theora) videos. Convert a video to .ogv with ffmpeg, for example:\n%s" % [what, FFMPEG_OGV_COMMAND]
	if ext in KNOWN_AUDIO_EXTENSIONS:
		msg += "\nConvert a sound to .ogg with:\n%s" % FFMPEG_OGG_COMMAND
	return msg


## Why the file at `path` does not look like a `ext` file, or "". Reads only
## the first HEADER_BYTES: WAV "RIFF....WAVE"; MP3 an ID3 tag or an MPEG audio
## frame sync; Ogg "OggS" with a Vorbis stream and no Theora one (.ogg) or with
## a Theora stream (.ogv).
static func header_problem(path: String, ext: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return "could not be read (error %d)" % FileAccess.get_open_error()
	var head: PackedByteArray = f.get_buffer(mini(HEADER_BYTES, f.get_length()))
	f.close()
	match ext:
		"wav":
			if head.size() < 12 or head.slice(0, 4).get_string_from_ascii() != "RIFF" \
					or head.slice(8, 12).get_string_from_ascii() != "WAVE":
				return "not a WAV file"
		"mp3":
			var id3: bool = head.size() >= 3 and head.slice(0, 3).get_string_from_ascii() == "ID3"
			var sync: bool = head.size() >= 2 and head[0] == 0xFF and (head[1] & 0xE0) == 0xE0
			if not (id3 or sync):
				return "not an MP3 file"
		"ogg", "ogv":
			if head.size() < 4 or head.slice(0, 4).get_string_from_ascii() != "OggS":
				return "not an Ogg file"
			var theora: bool = _contains(head, PackedByteArray([0x80, 0x74, 0x68, 0x65, 0x6f, 0x72, 0x61]))
			var vorbis: bool = _contains(head, PackedByteArray([0x01, 0x76, 0x6f, 0x72, 0x62, 0x69, 0x73]))
			if ext == "ogv" and not theora:
				return "not an Ogg Theora video (convert it with: %s)" % FFMPEG_OGV_COMMAND
			if ext == "ogg" and theora:
				return "this is an Ogg Theora video; rename it to .ogv"
			if ext == "ogg" and not vorbis:
				return "not an Ogg Vorbis sound (Opus and other Ogg codecs don't play; convert it with: %s)" % FFMPEG_OGG_COMMAND
	return ""


static func _contains(hay: PackedByteArray, needle: PackedByteArray) -> bool:
	var n := needle.size()
	if n == 0 or hay.size() < n:
		return false
	var i := hay.find(needle[0])
	while i >= 0 and i <= hay.size() - n:
		if hay.slice(i, i + n) == needle:
			return true
		i = hay.find(needle[0], i + 1)
	return false


# ============================== remove ========================================
## Removes the entry with this id and deletes its file. An entry whose file
## name is unsafe (hand-edited settings) is dropped from the registry and no
## file is touched. Returns {"ok", "code", "error", "entry"} (+ "warning" when
## the entry is gone but its file could not be deleted).
## Order: the registry without the entry is saved first, and the file is only
## deleted once that save worked. A failed save (code save_failed) puts the
## entry back in memory and leaves the file, so entry and file stay together.
## A file that can't be deleted after a good save (Windows: still open
## somewhere) stays in the folder as an orphan: harmless, never played, and
## new imports pick another name (_unique_file_name).
func remove_entry(id: String) -> Dictionary:
	# The migration may be moving this very file (an import copy is not: its
	# entry doesn't exist yet, so removing others meanwhile is fine).
	if busy_job() == JOB_MIGRATE:
		return _busy_result()
	var entries: Array[Dictionary] = _settings().custom_media_entries
	var idx := -1
	for i in entries.size():
		if str(entries[i].get("id", "")) == id and not id.is_empty():
			idx = i
			break
	if idx < 0:
		return _fail(E_NOT_FOUND, "No media with that id.")
	var entry: Dictionary = entries[idx]
	var path := absolute_path(entry)
	# Only files no other entry uses (an entry is never duplicated by import,
	# but settings.tres can be hand-edited).
	var shared := false
	for i in entries.size():
		if i != idx and str(entries[i].get("file", "")) == str(entry.get("file", "")):
			shared = true
	var kept: Array[Dictionary] = entries.duplicate()
	kept.remove_at(idx)
	_settings().custom_media_entries = kept
	var save_err := _persist()
	if save_err != OK:
		_settings().custom_media_entries = entries
		_log.w("Custom media: settings could not be saved (error %d); '%s' was not removed" % [save_err, str(entry.get("name", "?"))])
		return _fail(E_SAVE_FAILED, "The settings could not be saved (error %d), so '%s' was not removed. Try again; if it keeps failing, check the warning at the top of this window." % [save_err, str(entry.get("name", "?"))])
	var result := {"ok": true, "code": &"", "error": "", "entry": entry.duplicate()}
	if not shared and not path.is_empty() and FileAccess.file_exists(path):
		_remove_file(path)
		if FileAccess.file_exists(path):
			result["warning"] = "Removed from the list, but the file could not be deleted (it may still be open): %s" % path.get_file()
			_log.w("Custom media: %s" % result["warning"])
	_log.i("Custom media: removed '%s'" % (path.get_file() if not path.is_empty() else "<unsafe entry>"))
	return result


# ============================== loaders =======================================
## The playable stream for the entry with this id: an AudioStream (WAV, Ogg
## Vorbis, MP3) or a VideoStreamTheora. Null when the entry is missing, its
## file name is unsafe, or the file is missing, empty or can't be decoded.
func load_stream(id: String) -> Resource:
	var entry := find_entry(id)
	if entry.is_empty():
		return null
	return load_entry(entry)


func load_entry(entry: Dictionary) -> Resource:
	var problem := validate_entry(entry)
	if not problem.is_empty():
		_log.w("Custom media: '%s' can't be played: %s" % [str(entry.get("name", "?")), problem])
		return null
	return load_path(absolute_path(entry))


## Loads a .wav/.ogg/.mp3/.ogv file with Godot's runtime loaders (no import
## step, so it works on files in the user data dir). Null on failure.
static func load_path(path: String) -> Resource:
	if not FileAccess.file_exists(path):
		return null
	match path.get_extension().to_lower():
		"wav", "ogg", "mp3":
			return load_audio_file(path)
		"ogv":
			return load_video_file(path)
	return null


static func load_audio_file(path: String) -> AudioStream:
	var stream: AudioStream = null
	match path.get_extension().to_lower():
		"wav":
			stream = AudioStreamWAV.load_from_file(path)
		"ogg":
			stream = AudioStreamOggVorbis.load_from_file(path)
		"mp3":
			stream = AudioStreamMP3.load_from_file(path)
	if stream == null or stream.get_length() <= 0.0:
		return null
	return stream


## A VideoStreamTheora pointing at the file. Video is header-checked only
## (header_problem: Ogg + Theora identification header); frames are decoded
## when a VideoStreamPlayer in the tree plays it, so a damaged body is only
## found then (RSCustomMediaPlayer hides and frees a video that doesn't start).
static func load_video_file(path: String) -> VideoStreamTheora:
	if path.get_extension().to_lower() != "ogv" or not header_problem(path, "ogv").is_empty():
		return null
	var video := VideoStreamTheora.new()
	video.file = path
	return video


# ============================== names =========================================
## File name stem: lower case, [a-z0-9_-] only (anything else becomes "_"),
## no leading/trailing "_" or "-", at most MAX_STEM_LENGTH, never empty and
## never a Windows reserved device name.
static func sanitize_stem(stem: String) -> String:
	var out := ""
	for c: String in stem.to_lower():
		var ok: bool = (c >= "a" and c <= "z") or (c >= "0" and c <= "9") or c == "-"
		out += c if ok else "_"
	while out.contains("__"):
		out = out.replace("__", "_")
	out = out.lstrip("_-").rstrip("_-").left(MAX_STEM_LENGTH).rstrip("_-")
	if out.is_empty():
		out = "media"
	if out in WINDOWS_RESERVED:
		out = "media_" + out
	return out


## Display name: control characters removed, spaces collapsed, at most
## MAX_NAME_LENGTH characters, "Untitled" when nothing is left. Never used in
## a path.
static func sanitize_display_name(name: String) -> String:
	var out := ""
	for c: String in name:
		out += " " if c.unicode_at(0) < 32 or c.unicode_at(0) == 127 else c
	out = out.strip_edges()
	while out.contains("  "):
		out = out.replace("  ", " ")
	out = out.left(MAX_NAME_LENGTH).strip_edges()
	return out if not out.is_empty() else "Untitled"


## `stem.ext`, or `stem_2.ext`, `stem_3.ext`, ... when a file or an entry
## already has that name (compared in lower case, as on Windows), in the media
## folder or in the old folder still being moved from (legacy_root: a name in
## both would make absolute_path pick the old file).
func _unique_file_name(stem: String, ext: String) -> String:
	var taken: Dictionary = {}
	for e: Dictionary in _settings().custom_media_entries:
		taken[str(e.get("file", "")).to_lower()] = true
	var dirs: Array[String] = [_root_dir()]
	if not legacy_root.is_empty():
		dirs.append(_dir_path(legacy_root))
	for d: String in dirs:
		var dir := DirAccess.open(d)
		if dir != null:
			for f: String in dir.get_files():
				taken[f.to_lower()] = true
	var candidate := "%s.%s" % [stem, ext]
	var n := 2
	while taken.has(candidate) or taken.has(candidate + ".part"):
		candidate = "%s_%d.%s" % [stem, n, ext]
		n += 1
	return candidate


func _new_id() -> String:
	var used: Dictionary = {}
	for e: Dictionary in _settings().custom_media_entries:
		used[str(e.get("id", ""))] = true
	var id := ""
	while id.is_empty() or used.has(id):
		id = "m" + Crypto.new().generate_random_bytes(8).hex_encode()
	return id


# =========================== background jobs ==================================
# One Thread at a time (an import copy or the migration). The worker only
# touches files; everything else (registry, save, signals) runs on the main
# thread in the deferred _on_*_done handler.
func _start_job(kind: String, plan: Dictionary, work: Callable) -> bool:
	_cancel[0] = false
	_job_kind = kind
	_job_plan = plan
	_thread = Thread.new()
	if _thread.start(work) != OK:
		_log.w("Custom media: could not start a background thread; working in the foreground")
		_thread = null
		_job_kind = ""
		_job_plan = {}
		return false
	busy_changed.emit(true)
	return true


func _end_job() -> void:
	if _thread != null:
		_thread.wait_to_finish()
	_thread = null
	_job_kind = ""
	_job_plan = {}


## Quitting (RSMain._exit_tree): cancels a running copy or migration and waits
## for its thread. An import copy is removed (its ".part", and the finished copy
## if the cancel came too late: it is not in the registry yet), so no partial
## or unlisted file is left. A cancelled migration keeps every original; files
## already moved stay moved and the rest is moved at the next start.
func shutdown() -> void:
	if _thread == null:
		return
	_cancel[0] = true
	var kind := _job_kind
	var plan := _job_plan
	_end_job()
	_cancel[0] = false
	if kind == JOB_IMPORT and not plan.is_empty():
		_remove_file(str(plan.get("dest", "")) + PART_SUFFIX)
		if not _registry_uses(str(plan.get("file", ""))):
			_remove_file(str(plan.get("dest", "")))
		_log.i("Custom media: copy of '%s' cancelled on quit" % str(plan.get("file", "")))
	elif kind == JOB_MIGRATE:
		migration_state = MIGRATION_PARTIAL
		_log.i("Custom media: moving media into the data folder was interrupted on quit; it continues at the next start")
	busy_changed.emit(false)
	if kind == JOB_IMPORT:
		# Resume an awaiting import_file_async with a refusal (nothing was added).
		import_finished.emit(_fail(E_COPY_FAILED, "The copy was cancelled: %s" % str(plan.get("src", "")).get_file()))


func _registry_uses(file: String) -> bool:
	if file.is_empty():
		return false
	for e: Dictionary in _settings().custom_media_entries:
		if str(e.get("file", "")) == file:
			return true
	return false


# ============================== migration =====================================
## Moves media left in the old folder (legacy_root) into the media folder on a
## background thread. True when it started; false when there is nothing to move
## (no custom data folder, or no media in the old folder: then nothing is
## created or touched) or a job is running. migration_finished fires when done.
func start_migration() -> bool:
	if is_busy():
		return false
	if not _legacy_has_media():
		legacy_root = ""
		return false
	var plan := _migration_plan()
	# Job serial, as for imports: a cancelled run's deferred finish (queued by
	# its worker before shutdown() joined it) must not be taken for a later run.
	_job_serial += 1
	plan["job"] = _job_serial
	migration_state = MIGRATION_RUNNING
	if not _start_job(JOB_MIGRATE, plan, _migration_worker.bind(plan)):
		var applied := _apply_migration(_migrate_files(plan, _cancel, copy_fault_after_bytes, copy_chunk_bytes, copy_chunk_delay_usec))
		migration_finished.emit(applied)
		return false
	_log.i("Custom media: moving %d file(s) from the old media folder into the data folder in the background" % _media_files(plan.legacy_abs).size())
	return true


## The same move, synchronously (tests and scripts). Returns the result
## (_apply_migration); {"state": ...} only when there was nothing to do.
func migrate_now() -> Dictionary:
	if is_busy():
		return {"state": "busy"}
	if not _legacy_has_media():
		legacy_root = ""
		return {"state": migration_state}
	migration_state = MIGRATION_RUNNING
	return _apply_migration(_migrate_files(_migration_plan(), _cancel, copy_fault_after_bytes, copy_chunk_bytes, copy_chunk_delay_usec))


func _legacy_has_media() -> bool:
	if legacy_root.is_empty() or same_path(legacy_root, root):
		return false
	return not _media_files(ProjectSettings.globalize_path(_dir_path(legacy_root))).is_empty()


func _migration_plan() -> Dictionary:
	var referenced: Dictionary = {}
	for e: Dictionary in _settings().custom_media_entries:
		var f := str(e.get("file", ""))
		if is_safe_file_name(f):
			referenced[f] = true
	return {
		"legacy_abs": ProjectSettings.globalize_path(_dir_path(legacy_root)),
		"new_abs": ProjectSettings.globalize_path(_root_dir()),
		"referenced": referenced,
	}


func _migration_worker(plan: Dictionary) -> void:
	var res := _migrate_files(plan, _cancel, copy_fault_after_bytes, copy_chunk_bytes, copy_chunk_delay_usec)
	_on_migration_done.call_deferred(res, int(plan.get("job", -2)))


func _on_migration_done(res: Dictionary, job: int) -> void:
	if _thread == null or _job_kind != JOB_MIGRATE or int(_job_plan.get("job", -1)) != job:
		return # shut down meanwhile (a later run, if any, finishes on its own)
	_end_job()
	var applied := _apply_migration(res)
	busy_changed.emit(false)
	migration_finished.emit(applied)


## The file part of the migration (any thread; touches no settings or nodes).
## `plan`: {legacy_abs, new_abs, referenced: {file name: true} of the registry}.
## Returns {moved: [], deduped: [], kept_both: {old: new}, renamed: {old: new}
## (referenced; old file deleted by _apply_migration after the save), created:
## [names copied in this run], failed: {name: Error}, kept_source: [],
## parts_removed: int, unwritable, same_folder, cancelled: bool, error: int}.
## See "Migration" at the top of this file for the rules.
static func _migrate_files(plan: Dictionary, cancel: Array, fault_after: int = -1, chunk: int = COPY_CHUNK_BYTES, delay_usec: int = 0) -> Dictionary:
	var res := {"moved": [], "deduped": [], "kept_both": {}, "renamed": {}, "created": [], "failed": {},
		"kept_source": [], "parts_removed": 0, "unwritable": false, "same_folder": false, "cancelled": false, "error": OK}
	var old_dir: String = plan.legacy_abs
	var new_dir: String = plan.new_abs
	var referenced: Dictionary = plan.get("referenced", {})
	var media := _media_files(old_dir)
	if media.is_empty():
		return res
	var err := _make_dir_quiet(new_dir)
	if err != OK:
		res.unwritable = true
		res.error = err
		return res
	# Writable, and not the old folder under another name (symlink): a probe
	# file written here must not show up there.
	var probe_name := ".rs_migrate_probe_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()]
	var probe := new_dir.path_join(probe_name)
	var pf := FileAccess.open(probe, FileAccess.WRITE)
	if pf == null:
		res.unwritable = true
		res.error = FileAccess.get_open_error()
		return res
	pf.store_string("probe")
	pf.close()
	var same := FileAccess.file_exists(old_dir.path_join(probe_name))
	DirAccess.remove_absolute(probe)
	if same:
		res.same_folder = true
		return res
	res.parts_removed = _remove_part_files(new_dir)

	for f: String in media:
		if cancel[0]:
			res.cancelled = true
			break
		var src := old_dir.path_join(f)
		var dst := new_dir.path_join(f)
		if not FileAccess.file_exists(dst):
			var e := _copy_verified(src, dst, cancel, fault_after, chunk, delay_usec)
			if e == ERR_SKIP:
				res.cancelled = true
				break
			if e != OK:
				res.failed[f] = e
				continue
			res.created.append(f)
			res.moved.append(f)
			if DirAccess.remove_absolute(src) != OK:
				res.kept_source.append(f) # same bytes in both: harmless, deduped next run
			continue
		if _files_equal(src, dst):
			# An earlier run copied it and stopped before deleting the source.
			if DirAccess.remove_absolute(src) == OK:
				res.deduped.append(f)
			else:
				res.kept_source.append(f)
			continue
		# Same name, other bytes: keep both. Reuse a copy an earlier run left.
		var other := _identical_sibling(src, new_dir, f)
		if other.is_empty():
			other = _free_name(f, new_dir, old_dir, referenced)
			var e2 := _copy_verified(src, new_dir.path_join(other), cancel, fault_after, chunk, delay_usec)
			if e2 == ERR_SKIP:
				res.cancelled = true
				break
			if e2 != OK:
				res.failed[f] = e2
				continue
			res.created.append(other)
		if referenced.has(f):
			res.renamed[f] = other
		else:
			res.kept_both[f] = other
			if DirAccess.remove_absolute(src) != OK:
				res.kept_source.append(f)
	return res


## Main thread: applies _migrate_files' result. Fallback to the old folder when
## the new one is unusable or the same; renames registry entries for kept-both
## collisions and saves them, deleting each old file only after a good save (a
## failed save rolls the entries back and deletes nothing: the old file and the
## new copy both stay); removes ".part" leftovers and the old folder once it is
## empty. Adds "remaining" (media files still in the old folder), "state" and
## "save_error" to the result.
func _apply_migration(res: Dictionary) -> Dictionary:
	var old_dir := ProjectSettings.globalize_path(_dir_path(legacy_root if not legacy_root.is_empty() else LEGACY_ROOT))
	var new_dir := ProjectSettings.globalize_path(_root_dir())
	res["save_error"] = OK
	if res.get("unwritable", false) or res.get("same_folder", false):
		if res.get("same_folder", false):
			_log.i("Custom media: the data folder's media folder is the old media folder; nothing to move")
		else:
			_log.w("Custom media: the media folder in the data folder can't be created or written (error %d); keeping the media in the old folder %s" % [int(res.get("error", 0)), LEGACY_ROOT])
		root = legacy_root if not legacy_root.is_empty() else LEGACY_ROOT
		legacy_root = ""
		migration_state = MIGRATION_FALLBACK
		res["remaining"] = _media_files(old_dir).size()
		res["state"] = migration_state
		last_migration = res
		return res

	var renamed: Dictionary = res.get("renamed", {})
	if not renamed.is_empty():
		var before: Array[Dictionary] = _settings().custom_media_entries
		var after: Array[Dictionary] = []
		for e: Dictionary in before:
			var c: Dictionary = e.duplicate()
			var f := str(c.get("file", ""))
			if renamed.has(f):
				c["file"] = renamed[f]
			after.append(c)
		_settings().custom_media_entries = after
		var save_err := _persist()
		if save_err == OK:
			for f: String in renamed:
				var src := old_dir.path_join(f)
				if _files_equal(src, new_dir.path_join(str(renamed[f]))) and DirAccess.remove_absolute(src) == OK:
					res.moved.append(f)
				else:
					res.kept_source.append(f)
				_log.i("Custom media: '%s' was already taken in the data folder; kept both, the entry now uses '%s'" % [f, renamed[f]])
		else:
			# Roll back in memory, but keep the verified copies: a failed save can
			# still leave settings.tmp.tres with the renamed entries (RSLoader keeps
			# it when the final rename fails, and load_settings recovers it), and
			# such an entry must find its file. A kept copy that nothing uses is
			# reused by the next run (_identical_sibling), never copied again.
			_settings().custom_media_entries = before
			res["save_error"] = save_err
			_log.w("Custom media: settings could not be saved (error %d); %d file(s) stay in the old folder and are moved at the next start" % [save_err, renamed.size()])
			res["renamed"] = {}
	var kept_both: Dictionary = res.get("kept_both", {})
	for f: String in kept_both:
		_log.i("Custom media: '%s' was already taken in the data folder; kept both, the old one is now '%s'" % [f, kept_both[f]])
	var failed: Dictionary = res.get("failed", {})
	for f: String in failed:
		_log.w("Custom media: could not move '%s' (error %d); it stays in the old folder, keeps playing from there and is tried again at the next start" % [f, int(failed[f])])

	_remove_part_files(old_dir)
	var remaining := _media_files(old_dir).size()
	if remaining == 0:
		DirAccess.remove_absolute(old_dir) # only succeeds when empty (other files are never touched)
		legacy_root = ""
		migration_state = MIGRATION_DONE
	else:
		migration_state = MIGRATION_PARTIAL
	res["remaining"] = remaining
	res["state"] = migration_state
	_log.i("Custom media: moved %d file(s) into the data folder (%d duplicate(s) dropped, %d kept under a new name, %d not moved)" % [
		res.moved.size(), res.deduped.size(), kept_both.size() + (res.renamed as Dictionary).size(), remaining])
	last_migration = res
	return res


## Safe media file names in `dir` (sorted), [] when it can't be opened.
static func _media_files(dir: String) -> PackedStringArray:
	var out: PackedStringArray = []
	var da := DirAccess.open(dir)
	if da == null:
		return out
	for f: String in da.get_files():
		if is_safe_file_name(f):
			out.append(f)
	out.sort()
	return out


## Removes "<media name>.part" leftovers of interrupted copies in `dir`
## (nothing else). Only call while no copy is running. Returns how many.
static func _remove_part_files(dir: String) -> int:
	var da := DirAccess.open(dir)
	if da == null:
		return 0
	var n := 0
	for f: String in da.get_files():
		if f.ends_with(PART_SUFFIX) and is_safe_file_name(f.trim_suffix(PART_SUFFIX)):
			if DirAccess.remove_absolute(ProjectSettings.globalize_path(dir.path_join(f))) == OK:
				n += 1
	return n


## A file in `new_dir` named like `f` with a "_<n>" suffix (stem_2.ext, ...)
## whose bytes equal `src`, or "".
static func _identical_sibling(src: String, new_dir: String, f: String) -> String:
	var stem := f.get_basename()
	var ext := f.get_extension()
	var da := DirAccess.open(new_dir)
	if da == null:
		return ""
	for g: String in da.get_files():
		if g == f or g.get_extension() != ext or not g.get_basename().begins_with(stem + "_"):
			continue
		if not g.get_basename().trim_prefix(stem + "_").is_valid_int() or not is_safe_file_name(g):
			continue
		if _files_equal(src, new_dir.path_join(g)):
			return g
	return ""


## stem_2.ext, stem_3.ext, ... : the first name free in both folders, not used
## by the registry and with no ".part" of that name.
static func _free_name(f: String, new_dir: String, old_dir: String, referenced: Dictionary) -> String:
	var stem := f.get_basename()
	var ext := f.get_extension()
	var n := 2
	var c := "%s_%d.%s" % [stem, n, ext]
	while FileAccess.file_exists(new_dir.path_join(c)) or FileAccess.file_exists(old_dir.path_join(c)) \
			or FileAccess.file_exists(new_dir.path_join(c + PART_SUFFIX)) or referenced.has(c):
		n += 1
		c = "%s_%d.%s" % [stem, n, ext]
	return c


# ============================ verified copy ===================================
## Copies `src` to `dst` (absolute or user:// paths) without ever exposing a
## partial file under `dst`: written to dst + ".part" in chunks, flushed,
## compared byte for byte with `src`, then renamed to `dst`. Never overwrites:
## ERR_ALREADY_EXISTS when `dst` exists (checked before and right before the
## rename). On any failure the ".part" is removed and `src` is untouched.
## `cancel` is [bool], checked between chunks (ERR_SKIP when set). Any thread.
static func _copy_verified(src: String, dst: String, cancel: Array, fault_after: int = -1, chunk: int = COPY_CHUNK_BYTES, delay_usec: int = 0) -> Error:
	if FileAccess.file_exists(dst):
		return ERR_ALREADY_EXISTS
	var part := dst + PART_SUFFIX
	_remove_file(part)
	var fin := FileAccess.open(src, FileAccess.READ)
	if fin == null:
		var oe := FileAccess.get_open_error()
		return oe if oe != OK else ERR_FILE_CANT_OPEN
	var size := fin.get_length()
	var fout := FileAccess.open(part, FileAccess.WRITE)
	if fout == null:
		fin.close()
		return ERR_FILE_CANT_WRITE
	var step := maxi(chunk, 1)
	var done := 0
	var err := OK
	while done < size:
		if cancel[0]:
			err = ERR_SKIP
			break
		var buf := fin.get_buffer(mini(step, size - done))
		if buf.is_empty():
			err = ERR_FILE_CANT_READ
			break
		if not fout.store_buffer(buf):
			err = ERR_FILE_CANT_WRITE
			break
		done += buf.size()
		if fault_after >= 0 and done >= fault_after:
			err = ERR_FILE_CANT_WRITE
			break
		if delay_usec > 0:
			OS.delay_usec(delay_usec)
	fin.close()
	if err == OK:
		fout.flush()
		if fout.get_error() != OK and fout.get_error() != ERR_FILE_EOF:
			err = ERR_FILE_CANT_WRITE
	fout.close()
	if err == OK and not _files_equal(src, part):
		err = ERR_FILE_CORRUPT
	if err == OK and FileAccess.file_exists(dst):
		err = ERR_ALREADY_EXISTS
	if err == OK:
		err = DirAccess.rename_absolute(ProjectSettings.globalize_path(part), ProjectSettings.globalize_path(dst))
	if err != OK:
		_remove_file(part)
		return err
	if _file_size(dst) != size:
		_remove_file(dst) # the file just renamed into place is this copy
		return ERR_FILE_CORRUPT
	return OK


## True when both files exist, have the same size and the same bytes.
static func _files_equal(a: String, b: String) -> bool:
	var fa := FileAccess.open(a, FileAccess.READ)
	if fa == null:
		return false
	var fb := FileAccess.open(b, FileAccess.READ)
	if fb == null:
		fa.close()
		return false
	var size := fa.get_length()
	var same := size == fb.get_length()
	var left := size
	while same and left > 0:
		var n := mini(COPY_CHUNK_BYTES, left)
		var ba := fa.get_buffer(n)
		var bb := fb.get_buffer(n)
		same = ba.size() == n and ba == bb
		left -= n
	fa.close()
	fb.close()
	return same


## Creates the folder `abs_dir` (absolute path) and its missing parents without
## the engine error make_dir_recursive_absolute prints when it can't. First
## walks up to the nearest existing folder and refuses quietly
## (ERR_CANT_CREATE) when something that is not a folder is in the way (a file
## where a folder has to be, e.g. a data folder set below a file) or nothing
## above it exists (a missing drive or share). Then creates the missing levels
## one at a time with DirAccess.make_dir_absolute, which only returns an error
## code (read-only parent, dangling link: an Error, no engine error). OK when
## the folder exists already. Any thread.
static func _make_dir_quiet(abs_dir: String) -> Error:
	var cur := _strip_trailing_slash(abs_dir.strip_edges().replace("\\", "/"))
	if cur.is_empty():
		return ERR_INVALID_PARAMETER
	var missing: PackedStringArray = []
	while not DirAccess.dir_exists_absolute(cur):
		if FileAccess.file_exists(cur):
			return ERR_CANT_CREATE # a file where a folder has to be
		missing.append(cur)
		var up := _strip_trailing_slash(cur.get_base_dir())
		if up.is_empty() or up == cur:
			return ERR_CANT_CREATE # no existing folder above it
		cur = up
	for i in range(missing.size() - 1, -1, -1):
		var err := DirAccess.make_dir_absolute(missing[i])
		if not DirAccess.dir_exists_absolute(missing[i]):
			return err if err != OK and err != ERR_ALREADY_EXISTS else ERR_CANT_CREATE
	return OK


## `p` without trailing "/", except a root ("/", "C:/").
static func _strip_trailing_slash(p: String) -> String:
	while p.length() > 1 and p.ends_with("/") and not p.ends_with(":/"):
		p = p.trim_suffix("/")
	return p


## True when a file can be created (and removed again) in `abs_dir`.
static func _dir_writable(abs_dir: String) -> bool:
	var probe := abs_dir.path_join(".rs_write_probe_%d_%d" % [OS.get_process_id(), Time.get_ticks_usec()])
	var f := FileAccess.open(probe, FileAccess.WRITE)
	if f == null:
		return false
	f.close()
	DirAccess.remove_absolute(probe)
	return true


# ============================== helpers =======================================
static func _is_absolute_source(path: String) -> bool:
	return path.begins_with("user://") or path.begins_with("res://") or path.is_absolute_path()


static func _has_parent_segment(path: String) -> bool:
	var p := path.replace("\\", "/")
	for part: String in p.split("/"):
		if part == "..":
			return true
	return false


static func _file_size(path: String) -> int:
	if not FileAccess.file_exists(path):
		return -1
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return -1
	var n := f.get_length()
	f.close()
	return n


static func _remove_file(path: String) -> void:
	if FileAccess.file_exists(path):
		DirAccess.remove_absolute(ProjectSettings.globalize_path(path))


## Saves through `persist`. OK when there is nothing to call, or it returned OK
## or nothing (null); otherwise the Error it returned (a non-Error value counts
## as FAILED).
func _persist() -> Error:
	if not persist.is_valid():
		return OK
	var r: Variant = persist.call()
	if typeof(r) == TYPE_NIL:
		return OK
	if typeof(r) == TYPE_INT:
		var code: int = r
		return code as Error
	return FAILED


static func _fail(code: StringName, message: String) -> Dictionary:
	return {"ok": false, "code": code, "error": message, "entry": {}}
