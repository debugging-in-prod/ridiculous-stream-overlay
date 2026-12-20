class_name RSPaidLedger
extends RefCounted
## Paid-effect state that has to survive a quit or crash, so each paid effect
## runs exactly once (RSCustom owns it, see RSCustom._save_paid_ledger /
## _load_paid_ledger):
## - seen: the paid relay event ids already handled (RSCustom.paid_seen and
##   cheer_seen), the relay channel-point redemption ids
##   (RSCustom.redemption_seen) and the relay follow / sub / raid ids
##   (RSCustom.audience_seen). They are written BEFORE the effect runs, so an event nivek
##   re-delivers after a crash (the relay cursor is persisted after the event is
##   handled) is skipped as a duplicate instead of running a second time.
## - pending: paid triggers waiting in RSCustom.jumpscare_queue (or sitting out
##   its gap), restored into the queue when the overlay starts. One leaves the
##   file when its run starts, so a scare that crashes the app is not replayed
##   at every launch.
##
## Stored as JSON in user://paid_effects.json, next to the relay cursor
## (user://nivek_relay_cursor.txt), never in settings.tres. Written to a tmp
## file and renamed over the real one, like RSNivekRelay.write_cursor_file
## (same Windows remove-then-rename fallback). A missing, unreadable or corrupt
## file reads as empty (warning logged), never as an error. An unreadable or
## corrupt main file (it exists but can't be opened or parsed, and no complete
## tmp was used) is first renamed to a free name, paid_effects.json.bad (or
## .bad.1, .bad.2, ... if that exists), so the next save doesn't write over the
## saved seen ids and waiting scares (preserve_bad_file). If it can't be moved
## (no free name, or the rename fails), read_file adds "save_blocked": true to
## what it returns and RSCustom writes no ledger for the rest of the session,
## so the file (and the ids in it) stays as it is.
##
## Format (version 1):
##   {"version": 1,
##    "seen": {"paid": ["power_up:<id>", ...], "cheer": ["cheer:<id>", ...],
##             "redemption": ["redemption:<id>", ...],
##             "audience": ["follow:<id>", "subscribe:<id>", "raid:<id>", ...]},
##    "pending": [{"table": "power_up" | "extension", "key": "<entry key>",
##                 "event": RSTwitchEventData.to_persist_dict()}, ...]}
## Unknown keys are ignored, so a later version can add fields. "redemption"
## and "audience" were added later without a version change: an older file
## without them reads as none, and an older build reading a newer file ignores
## them.

static var _log: TwitchLogger = TwitchLogger.new(&"RSPaidLedger")

const PATH := "user://paid_effects.json"
## Written first, then renamed over PATH (write_file).
const TMP_PATH := "user://paid_effects.json.tmp"
const VERSION := 1
## Suffix of the name an unreadable main file is moved to (preserve_bad_file).
const BAD_SUFFIX := ".bad"
## free_bad_path tries BAD_SUFFIX, then BAD_SUFFIX + ".1" up to this index.
const BAD_MAX_INDEX := 99


## An empty ledger in the normalised shape read_file returns.
static func empty() -> Dictionary:
	return {"version": VERSION, "seen": {"paid": [], "cheer": [], "redemption": [], "audience": []}, "pending": []}


## The ledger stored in `path`, normalised (see empty()). A complete tmp file
## (it parses as a JSON object) wins over the main file: it is the newest write
## whose rename never happened (crash, or a failed rename on Windows). Missing,
## unreadable or corrupt files read as empty; an unreadable or corrupt main file
## is moved aside first (preserve_bad_file), a missing one is not. If it could
## not be moved aside, the empty ledger returned also has "save_blocked": true
## (never written to disk): the caller must not save over the file. Static and
## path-driven so the smoke test can use temp paths.
static func read_file(path: String, tmp_path: String) -> Dictionary:
	var tmp: Variant = _parse(tmp_path)
	if tmp != null:
		_log.i("paid ledger: using the complete tmp file %s" % tmp_path)
		return normalise(tmp)
	if not FileAccess.file_exists(path):
		return empty()
	var main: Variant = _parse(path)
	if main == null:
		var kept := preserve_bad_file(path)
		var where := ("kept it as %s" % kept) if not kept.is_empty() \
			else "could not move it aside, so it is not saved over this session"
		var msg := "paid ledger: %s is unreadable or corrupt, starting empty; %s" % [path, where]
		_log.w(msg)
		push_warning("RSPaidLedger: " + msg)
		var out := empty()
		if kept.is_empty():
			out["save_blocked"] = true
		return out
	return normalise(main)


## The first free name among path + BAD_SUFFIX, path + BAD_SUFFIX + ".1", ...
## (up to BAD_MAX_INDEX), or "" if none is free. Never an existing file.
static func free_bad_path(path: String) -> String:
	var candidate := path + BAD_SUFFIX
	if not FileAccess.file_exists(candidate):
		return candidate
	for i in range(1, BAD_MAX_INDEX + 1):
		candidate = "%s%s.%d" % [path, BAD_SUFFIX, i]
		if not FileAccess.file_exists(candidate):
			return candidate
	return ""


## Renames the unreadable file at `path` to free_bad_path(path), so an existing
## .bad file is never overwritten. Returns the new path, or "" if it could not be
## moved (no free name, or the rename failed, e.g. the file is locked on
## Windows); both are logged. A rename needs only the folder to be writable, so
## a file that exists but can't be opened is usually kept too.
static func preserve_bad_file(path: String) -> String:
	var bad := free_bad_path(path)
	if bad.is_empty():
		_log.w("paid ledger: no free name to keep the unreadable %s (%s to %s.%d all exist)" % [
			path, path + BAD_SUFFIX, path + BAD_SUFFIX, BAD_MAX_INDEX])
		return ""
	var err := DirAccess.rename_absolute(ProjectSettings.globalize_path(path), ProjectSettings.globalize_path(bad))
	if err != OK:
		_log.w("paid ledger: could not rename the unreadable %s to %s: %s" % [path, bad, error_string(err)])
		return ""
	_log.w("paid ledger: renamed the unreadable %s to %s" % [path, bad])
	return bad


## Keeps only well-formed parts of a parsed ledger: id lists of non-empty
## strings, pending items with string table / key and an object event.
static func normalise(d: Dictionary) -> Dictionary:
	var out := empty()
	var seen_v: Variant = d.get("seen")
	if seen_v is Dictionary:
		for set_name: String in ["paid", "cheer", "redemption", "audience"]:
			var ids_v: Variant = (seen_v as Dictionary).get(set_name)
			if ids_v is Array:
				var ids: Array = []
				for id_v: Variant in ids_v:
					if id_v is String and not (id_v as String).is_empty():
						ids.append(id_v)
				out["seen"][set_name] = ids
	var pending_v: Variant = d.get("pending")
	if pending_v is Array:
		var pending: Array = []
		for item_v: Variant in pending_v:
			if not (item_v is Dictionary):
				continue
			var item: Dictionary = item_v
			if item.get("table") is String and item.get("key") is String and item.get("event") is Dictionary:
				pending.append({"table": item["table"], "key": item["key"], "event": item["event"]})
		out["pending"] = pending
	return out


## Writes `ledger` as JSON to `tmp_path`, then renames it over `path`. OK or
## the error (logged); on a failed rename the complete tmp is kept, and
## read_file prefers it.
static func write_file(path: String, tmp_path: String, ledger: Dictionary) -> Error:
	var f := FileAccess.open(tmp_path, FileAccess.WRITE)
	if f == null:
		var open_err := FileAccess.get_open_error()
		_log.w("could not write paid ledger %s: %s" % [tmp_path, error_string(open_err)])
		return open_err
	f.store_string(JSON.stringify(ledger))
	f.close()
	var src := ProjectSettings.globalize_path(tmp_path)
	var dst := ProjectSettings.globalize_path(path)
	var result := DirAccess.rename_absolute(src, dst)
	# Windows: a rename onto an existing file can fail; remove it and retry (a
	# crash in between leaves just the complete tmp, which read_file uses).
	if result != OK and FileAccess.file_exists(path):
		DirAccess.remove_absolute(dst)
		result = DirAccess.rename_absolute(src, dst)
	if result != OK:
		_log.w("could not move paid ledger %s to %s: %s" % [tmp_path, path, error_string(result)])
	return result


# The file parsed as a JSON object, or null (missing, unreadable, not JSON, or
# not an object: a truncated write never parses).
static func _parse(path: String) -> Variant:
	if not FileAccess.file_exists(path):
		return null
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		_log.w("could not open paid ledger %s: %s" % [path, error_string(FileAccess.get_open_error())])
		return null
	var text := f.get_as_text()
	f.close()
	var json := JSON.new()
	if json.parse(text) != OK or not (json.data is Dictionary):
		return null
	return json.data
