## Local custom media store and loader (M5): sounds and videos the streamer
## adds. Files are copied into user://custom_media/ on this PC and played from
## there; nothing is ever uploaded or hosted (CLAUDE.md, ROADMAP.md section 1).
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
## Works the same on Windows and Linux: paths go through
## ProjectSettings.globalize_path, file names are compared in lower case
## (Windows file names are case-insensitive) and Windows reserved device names
## (CON, NUL, COM1, ...) are never generated.
extends RefCounted

## Where imported files live (user data dir, never the repo or the export).
const DEFAULT_ROOT := "user://custom_media/"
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

## Settings holding the agreement flag and the registry. Null = RS.settings at
## call time (RS replaces its settings object when it loads them).
var settings: RSSettings
## Media folder. Tests use a throwaway one; the app uses DEFAULT_ROOT.
var root: String = DEFAULT_ROOT
## Called with no arguments after the registry changed (import, remove), so the
## owner can save it. RS.custom_media calls RS.save_settings(). May return an
## Error: anything but OK (or null / no return value) counts as a failed save
## and rolls the change back (see the top of this file).
var persist: Callable

static var _log: TwitchLogger = TwitchLogger.new(&"RSCustomMedia")


func _init(p_settings: RSSettings = null, p_root: String = DEFAULT_ROOT, p_persist: Callable = Callable()) -> void:
	settings = p_settings
	root = p_root
	persist = p_persist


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


## Full path of the entry's file, or "" when its file name is not safe.
func absolute_path(entry: Dictionary) -> String:
	var file := str(entry.get("file", ""))
	if not is_safe_file_name(file):
		return ""
	return _root_dir().path_join(file)


func _root_dir() -> String:
	if root.ends_with("/") and not root.ends_with("://") and root.length() > 1:
		return root.trim_suffix("/")
	return root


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
## as before).
func import_file(source_path: String, display_name: String = "") -> Dictionary:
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

	var dir := _root_dir()
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir)):
		var mk := DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(dir))
		if mk != OK:
			return _fail(E_COPY_FAILED, "Could not create the media folder (error %d)." % mk)
	var file := _unique_file_name(sanitize_stem(src.get_file().get_basename()), ext)
	var dest := dir.path_join(file)
	var part := dest + ".part"
	var err := DirAccess.copy_absolute(ProjectSettings.globalize_path(src), ProjectSettings.globalize_path(part))
	if err == OK:
		err = DirAccess.rename_absolute(ProjectSettings.globalize_path(part), ProjectSettings.globalize_path(dest))
	if err != OK or _file_size(dest) != size:
		_remove_file(part)
		_remove_file(dest)
		return _fail(E_COPY_FAILED, "Could not copy the file into the media folder (error %d): %s" % [err, src.get_file()])
	if load_path(dest) == null:
		_remove_file(dest)
		return _fail(E_DECODE_FAILED, "Godot could not play this file; it may be damaged or use an unusual encoding: %s" % src.get_file())

	var entry := {
		"id": _new_id(),
		"name": sanitize_display_name(display_name if not display_name.strip_edges().is_empty() else src.get_file().get_basename()),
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
## already has that name (compared in lower case, as on Windows).
func _unique_file_name(stem: String, ext: String) -> String:
	var taken: Dictionary = {}
	for e: Dictionary in _settings().custom_media_entries:
		taken[str(e.get("file", "")).to_lower()] = true
	var dir := DirAccess.open(_root_dir())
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
