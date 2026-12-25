# ================== #
#      RSBoot.gd     #
# ================== #
# First autoload (project.godot [autoload], before RS). Checks the import cache
# before RS boots, and repairs it or stops instead of half-starting.
#
# Why: .godot/ is gitignored. After a pull that adds class_name scripts, a run
# without --import (and without opening the editor) keeps the old
# .godot/global_script_class_cache.cfg. Every script that uses a new class then
# fails to parse and RS half-starts as a bare Control (issue #48).
#
# How: _init() runs when this autoload is instantiated, before rs_main.tscn is
# even loaded. It reads the `class_name` line of the project's scripts
# (SCAN_DIRS) and compares them with ProjectSettings.get_global_class_list(),
# which is that cache file. _ready() then acts:
#   - nothing missing: one "RSBOOT ok ..." line, nothing else.
#   - missing, editor build, not repaired yet: runs
#     `<this binary> --headless --path <project> --import` synchronously, then
#     restarts the app with the same command line (OS.set_restart_on_exit +
#     quit). The restarted process gets RSO_BOOT_REPAIRED=1 (loop guard: one
#     repair per launch).
#   - missing after a repair, or not an editor build: prints how to fix it,
#     shows OS.alert (not when headless) and quits with STALE_CACHE_EXIT.
# While repairing or failing, boot_ok is false and the project's scenes are not
# loaded at all: _init() puts StubSceneLoader in front of the engine's loaders,
# so the RS autoload and the main scene, which the engine still loads before
# this process can quit, are empty nodes. The class list of a running process
# can't be refreshed, so loading them would only print a parse error for every
# script that uses a new class (issue #118). RSMain._ready() also returns at
# once when boot_ok is false. So RS loads no settings and saves nothing.
#
# Exported builds have no plain .gd sources to scan (and bake the cache), so
# the check finds nothing to compare and is a no-op there.
#
# Engine API only: no class_name of this project is used, so this script still
# parses when the cache is stale or .godot/ is missing.
#
# Test hook: RSO_BOOT_REPAIR_DRY_RUN=1 prints the decision line
# ("RSBOOT missing=[...] action=...") and quits with DRY_RUN_EXIT, without
# importing or restarting. See docs/TESTING.md (stale_class_cache steps).
extends Node

const DRY_RUN_EXIT := 42
const STALE_CACHE_EXIT := 3
const ENV_DRY_RUN := "RSO_BOOT_REPAIR_DRY_RUN"
const ENV_REPAIRED := "RSO_BOOT_REPAIRED"
## Folders scanned recursively for class_name scripts; res:// itself is scanned
## without recursion (RSMain.gd). Editor-only plugins, tests and examples are
## left out. Hidden folders and folders with a .gdignore are skipped.
const SCAN_DIRS: Array[String] = [
	"res://classes",
	"res://instances",
	"res://lib",
	"res://ui",
]
## A class_name line comes before the first member; stop reading a file there,
## or after this many lines.
const MAX_HEADER_LINES := 200

## False while repairing + restarting, failing, or in a dry run. No project scene
## is loaded then (StubSceneLoader), and RSMain._ready() returns at once.
var boot_ok: bool = true
## Classes declared in the scanned scripts but missing from the cache (sorted).
var missing: PackedStringArray = []
## "none", "import+restart" or "error".
var action: String = "none"

var _class_re := RegEx.create_from_string("^(?:@\\w+(?:\\([^)]*\\))?\\s+)*class_name\\s+([A-Za-z_][A-Za-z0-9_]*)")
var _stop_re := RegEx.create_from_string("^(?:(?:func|static|var|const|signal|enum|class)\\b|@export|@onready)")
var _files_scanned: int = 0


func _init() -> void:
	var t0 := Time.get_ticks_usec()
	var declared := _scan_declared_classes()
	var cached: Dictionary = {}
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		cached[String(entry.get("class", ""))] = String(entry.get("path", ""))
	var names: Array = declared.keys()
	names.sort()
	for n: String in names:
		if not cached.has(n):
			missing.append(n)
		elif cached[n] != declared[n] and not FileAccess.file_exists(cached[n]):
			# Cached under a path that no longer exists (the script moved). A
			# different path that exists is fine (a class_name declared twice).
			missing.append(n)
	var ms := (Time.get_ticks_usec() - t0) / 1000.0
	var dry_run := OS.get_environment(ENV_DRY_RUN) == "1"
	var repaired := OS.get_environment(ENV_REPAIRED) == "1"
	var editor := OS.has_feature("editor")
	if not missing.is_empty():
		boot_ok = false
		action = "import+restart" if editor and not repaired else "error"
	if dry_run:
		boot_ok = false
	if not boot_ok:
		# The engine loads the next autoload (rs_main.tscn) right after this.
		ResourceLoader.add_resource_format_loader(StubSceneLoader.new(), true)
	if missing.is_empty() and not dry_run:
		print("RSBOOT ok classes=%d files=%d ms=%.1f pid=%d%s" % [
			declared.size(), _files_scanned, ms, OS.get_process_id(), " after_repair=1" if repaired else ""])
	else:
		print("RSBOOT missing=[%s] action=%s editor=%s after_repair=%s dry_run=%s classes=%d ms=%.1f pid=%d" % [
			", ".join(missing), action, editor, repaired, dry_run, declared.size(), ms, OS.get_process_id()])


func _ready() -> void:
	if OS.get_environment(ENV_DRY_RUN) == "1":
		print("RSBOOT dry run: no import, no restart, exit %d" % DRY_RUN_EXIT)
		get_tree().quit(DRY_RUN_EXIT)
		return
	match action:
		"import+restart":
			_repair_and_restart()
		"error":
			_fail()


## Runs the headless import with this (editor) binary, then restarts.
func _repair_and_restart() -> void:
	var exe := OS.get_executable_path()
	var project_dir := ProjectSettings.globalize_path("res://")
	# An argument array, no shell: paths with spaces need no quoting here
	# (Godot quotes them itself on Windows).
	var args := PackedStringArray(["--headless", "--path", project_dir, "--import"])
	print("RSBOOT repairing: \"%s\" %s" % [exe, " ".join(args)])
	var output: Array = []
	var t0 := Time.get_ticks_msec()
	var code := OS.execute(exe, args, output, true)
	print("RSBOOT import exit=%d secs=%.1f" % [code, (Time.get_ticks_msec() - t0) / 1000.0])
	# Only a failed import: a good one ends in editor-only noise (plugin and
	# leak messages) that reads like overlay errors in the startup log.
	if code != 0:
		_print_tail(output, 15)
	# Restart even if the import failed: the restarted process re-checks and,
	# with RSO_BOOT_REPAIRED set, shows the error instead of repairing again.
	OS.set_environment(ENV_REPAIRED, "1")
	var restart_args := _restart_args()
	print("RSBOOT repaired: restarting with %s" % " ".join(restart_args))
	OS.set_restart_on_exit(true, restart_args)
	get_tree().quit(0)


## The command line for the restart: this run's engine arguments, plus --path
## if the project was found another way, --headless if this run is headless
## without the flag, and the user arguments after "--".
func _restart_args() -> PackedStringArray:
	var args := OS.get_cmdline_args()
	var out := PackedStringArray()
	var has_path := false
	for a: String in args:
		if a == "--path" or a.begins_with("--path=") or a == "--main-pack" or a == "--upwards" or a == "-u":
			has_path = true
	if not has_path:
		out.append_array(PackedStringArray(["--path", ProjectSettings.globalize_path("res://")]))
	out.append_array(args)
	if DisplayServer.get_name() == "headless" and not args.has("--headless") and not args.has("--display-driver"):
		out.append("--headless")
	var user_args := OS.get_cmdline_user_args()
	if not user_args.is_empty() and not args.has("--") and not args.has("++"):
		out.append("--")
		out.append_array(user_args)
	return out


func _fail() -> void:
	var why := ""
	if OS.get_environment(ENV_REPAIRED) == "1":
		why = "An automatic import already ran and did not fix it.\n"
	elif not OS.has_feature("editor"):
		why = "This Godot binary is not an editor build, so it can't import the project.\n"
	var godot := ("\"%s\"" % OS.get_executable_path()) if OS.has_feature("editor") else "<godot editor binary>"
	var msg := "Ridiculous Stream can't start: the Godot import cache (.godot/) is stale or missing.\nMissing classes: %s\n%sFix: open the project once in the Godot editor, or run\n  %s --headless --path \"%s\" --import\nthen start the overlay again." % [
		", ".join(missing), why, godot, ProjectSettings.globalize_path("res://")]
	printerr(msg)
	if DisplayServer.get_name() != "headless":
		OS.alert(msg, "Ridiculous Stream: stale import cache")
	get_tree().quit(STALE_CACHE_EXIT)


## class_name -> script path for every scanned script that declares one. The
## first declaration of a name wins.
func _scan_declared_classes() -> Dictionary:
	var out: Dictionary = {}
	_scan_dir("res://", false, out)
	for dir_path: String in SCAN_DIRS:
		_scan_dir(dir_path, true, out)
	return out


func _scan_dir(dir_path: String, recursive: bool, out: Dictionary) -> void:
	var da := DirAccess.open(dir_path)
	if da == null or da.file_exists(".gdignore"):
		return
	for f: String in da.get_files():
		if f.get_extension() != "gd":
			continue
		_files_scanned += 1
		var path := dir_path.path_join(f)
		var cls := _read_class_name(path)
		if not cls.is_empty() and not out.has(cls):
			out[cls] = path
	if recursive:
		for sub: String in da.get_directories():
			if not sub.begins_with("."):
				_scan_dir(dir_path.path_join(sub), true, out)


## The name in the script's `class_name` line, or "" if it has none.
func _read_class_name(path: String) -> String:
	var f := FileAccess.open(path, FileAccess.READ)
	if f == null:
		return ""
	var n := 0
	while n < MAX_HEADER_LINES and not f.eof_reached():
		var line := f.get_line().strip_edges()
		n += 1
		if line.is_empty() or line.begins_with("#"):
			continue
		var m := _class_re.search(line)
		if m != null:
			return m.get_string(1)
		if _stop_re.search(line) != null:
			return ""
	return ""


func _print_tail(output: Array, max_lines: int) -> void:
	if output.is_empty():
		return
	var lines := str(output[0]).strip_edges().split("\n")
	for i in range(maxi(lines.size() - max_lines, 0), lines.size()):
		print("RSBOOT import| %s" % lines[i])


## Loads every scene file as one plain, scriptless Node. Installed only in a
## process that is about to quit (boot_ok false); never removed there, the engine
## drops script loaders at exit.
class StubSceneLoader extends ResourceFormatLoader:
	func _is_scene(path: String) -> bool:
		return path.get_extension().to_lower() in ["tscn", "scn"]

	func _recognize_path(path: String, _type: StringName) -> bool:
		return _is_scene(path)

	func _get_resource_type(path: String) -> String:
		return "PackedScene" if _is_scene(path) else ""

	func _load(_path: String, _original_path: String, _use_sub_threads: bool, _cache_mode: int) -> Variant:
		var root := Node.new()
		root.name = "RSBootStub"
		var scene := PackedScene.new()
		var err := scene.pack(root)
		root.free()
		if err != OK:
			return err
		return scene
