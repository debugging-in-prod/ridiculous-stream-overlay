# Chaos mode frame-time benchmark (phase 1 of cranking up RSGoalUnlock's Chaos
# mode; changes nothing in RSGoalUnlock). Needs a real display driver (not
# --headless) so the rendering cost is real. Use the wrapper:
#   bash tests/run_chaos_bench.sh <godot> [--counts=69,250,...] [--capture=<dir>]
#        [--capture-at=<n>] [--settle=<s>] [--record=<s>] [--capped]
#   bash tests/run_chaos_bench.sh <godot> --chaos-capture=<file.png>
#
# Boots the main scene like the smoke test (network stubbed, throwaway user data
# dir), starts the overlay through RS.win_config.btn_primary (Save & Start, as
# tests/smoke_all.gd does) and waits for the physics scene. Then:
#  - baseline: no beans, no effects; records frame deltas for --record seconds
#    and prints "BENCH baseline beans=0 bodies=<n> frames=<k> avg_ms=... ...".
#  - for each bean count (default COUNTS): clears the bodies, turns on the chaos
#    visuals (RSGoalUnlock speed lines + snow), spawns that many fake beans with
#    the same RSBeansParam as RSCustom.spawn_fake_beans, in concurrent waves of
#    <= WAVE_MAX through RS.physic_scene.add_image_bodies (this bypasses
#    spawn_fake_beans' clamp of counts > 100 to randi_range(50, 100)), waits for
#    them, sets zero-G and shakes like the chaos bundle, settles --settle s
#    (default 1.5), records --record s (default 4) and prints
#    "BENCH beans=<n> bodies=<obj_count> frames=<k> avg_ms=<x> p95_ms=<y>
#     max_ms=<z> fps=<f> phys_avg_ms=<a> phys_max_ms=<b>".
#    phys_* is Performance.TIME_PHYSICS_PROCESS sampled once per frame.
#  - --capture=<dir> saves the main viewport as <dir>/chaos_bench_<n>.png at the
#    end of each count's settle (only count <n> with --capture-at=<n>).
#  - --chaos-capture=<file.png> runs only the real chaos bundle as shipped
#    (RSGoalUnlock.play("chaos"): CHAOS_BEANS beans in waves, shakes, zero-G,
#    bottom fire, boosted speed lines and snow), saves the viewport at 40 % of
#    its length, waits for its end, prints its steps and waves, then
#    "BENCH chaos_bundle beans=<total> bodies=<at 40 %> ..." with avg/p95/max
#    over the whole bundle (and bodies_peak / bodies_end on the line before).
# Frame rate is uncapped (vsync off, Engine.max_fps 0) so the ceiling shows;
# --capped keeps the project's 60 fps cap and vsync.
# Prints a BENCH_INFO line (display, window, GPU adapter), then BENCH_OK and
# exits 0; BENCH_FAIL and exit 1 on an error.
extends Node

const Isolation := preload("res://tests/test_isolation.gd")
const COUNTS: PackedInt32Array = [69, 250, 500, 800, 1200, 1600, 2000]
## One add_image_bodies call spawns at most this many (one per physics frame).
const WAVE_MAX := 100
const CHAOS_CAPTURE_AT := 0.4

var _rec := false
var _last_us := 0
var _deltas := PackedFloat64Array()
var _phys := PackedFloat64Array()
var _peak_bodies := 0


func _ready() -> void:
	# Before the first await: RS creates the relay one frame from now.
	var stub_err := Isolation.stub_network(RS)
	if not stub_err.is_empty():
		_fail(stub_err)
		return
	if not Isolation.is_isolated():
		_fail("user data dir '%s' is not inside RSO_SMOKE_DATA_DIR; run tests/run_chaos_bench.sh" % OS.get_user_data_dir())
		return
	if DisplayServer.get_name() == "headless":
		_fail("needs a real display driver (x11 or wayland), not --headless")
		return
	var counts := _counts()
	if counts.is_empty():
		_fail("bad --counts=%s (comma-separated bean counts > 0)" % _arg("--counts="))
		return
	await RS.all_started
	RS.win_config.btn_primary.pressed.emit()
	var up: bool = await _until(_overlay_up, 20.0)
	if not up:
		_fail("overlay did not start or no physics scene (overlay_active=%s)" % RS.overlay_active)
		return
	# After Save & Start (which applies the config window's values). Default on.
	RS.settings.goal_unlock_effects_enabled = true
	var capped := OS.get_cmdline_user_args().has("--capped")
	if not capped:
		DisplayServer.window_set_vsync_mode(DisplayServer.VSYNC_DISABLED)
		Engine.max_fps = 0
	await _wait(1.0)
	var root := get_window()
	print("BENCH_INFO display=%s window=%s vsync=%d max_fps=%d physics_tps=%d adapter='%s' vendor='%s'" % [
		DisplayServer.get_name(), root.size, DisplayServer.window_get_vsync_mode(), Engine.max_fps,
		Engine.physics_ticks_per_second, RenderingServer.get_video_adapter_name(),
		RenderingServer.get_video_adapter_vendor()])

	var chaos_path := _arg("--chaos-capture=")
	if not chaos_path.is_empty():
		var err: String = await _chaos_capture(chaos_path)
		if not err.is_empty():
			_fail(err)
			return
	else:
		var settle := _float_arg("--settle=", 1.5)
		var record := _float_arg("--record=", 4.0)
		var cap_dir := _arg("--capture=")
		var cap_at := _arg("--capture-at=").to_int()
		await _clear_bodies()
		await _wait(settle)
		await _record(record)
		_print_stats("baseline ", 0, RS.physic_scene.obj_count)
		for n: int in counts:
			var err: String = await _bench(n, settle, record, cap_dir if (cap_at <= 0 or cap_at == n) else "")
			if not err.is_empty():
				_fail(err)
				return
		_chaos_off()
		await _clear_bodies()
	print("BENCH_OK")
	get_tree().quit(0)


func _process(_d: float) -> void:
	if not _rec:
		return
	var now := Time.get_ticks_usec()
	if _last_us > 0:
		_deltas.append(float(now - _last_us) / 1000.0)
		_phys.append(Performance.get_monitor(Performance.TIME_PHYSICS_PROCESS) * 1000.0)
	_last_us = now
	_peak_bodies = maxi(_peak_bodies, RS.physic_scene.obj_count)


func _bench(n: int, settle: float, record: float, cap_dir: String) -> String:
	var ps: RSPhysicsScene = RS.physic_scene
	_chaos_off()
	await _clear_bodies()
	_chaos_visuals_on()
	var target := ps.obj_count + n
	var left := n
	while left > 0:
		var wave := mini(left, WAVE_MAX)
		ps.add_image_bodies(_bean_param(wave)) # coroutine, not awaited: waves run together
		left -= wave
	await _spawned(target)
	ps.interpolate_gravity(0.0)
	RS.custom.shake_bodies()
	await _wait(settle)
	if not cap_dir.is_empty():
		var err: String = await _save_viewport(cap_dir.path_join("chaos_bench_%d.png" % n))
		if not err.is_empty():
			return err
	RS.custom.shake_bodies()
	await _record(record)
	_print_stats("", n, ps.obj_count)
	return ""


## The real chaos bundle, for a "before" image: capture at CHAOS_CAPTURE_AT of
## its length, frame stats over the whole bundle.
func _chaos_capture(path: String) -> String:
	var u: RSGoalUnlock = RS.goal_unlock
	await _clear_bodies()
	var done := [false]
	var on_done := func(_k: String) -> void: done[0] = true
	u.effect_finished.connect(on_done)
	_start_rec()
	if not u.play(RSGoalUnlock.KEY_CHAOS):
		return "RSGoalUnlock.play('chaos') was not accepted"
	await _wait(u.chaos_s() * CHAOS_CAPTURE_AT)
	var bodies: int = RS.physic_scene.obj_count
	var err: String = await _save_viewport(path)
	if not err.is_empty():
		return err
	var finished: bool = await _until(func(): return done[0], u.chaos_s() + 5.0)
	if not finished:
		return "chaos bundle did not finish"
	_rec = false
	u.effect_finished.disconnect(on_done)
	print("BENCH chaos_bundle steps=%s skipped=%s" % [",".join(u.last_steps), ",".join(u.last_skipped)])
	print("BENCH chaos_bundle waves=%s beans_spawned=%d shake_impulses=%d bodies_peak=%d bodies_end=%d" % [
		u.last_wave_sizes, u.last_beans_spawned, u.last_shake_pulses, _peak_bodies, RS.physic_scene.obj_count])
	_print_stats("chaos_bundle ", u.chaos_beans(), bodies)
	return ""


## Same parameters as RSCustom.spawn_fake_beans (plain numeric count), with
## spawn_count = `count` so one add_image_bodies call spawns the whole wave.
func _bean_param(count: int) -> RSBeansParam:
	var p := RSBeansParam.new()
	p.img_paths = ["can.png"]
	p.sfx_paths = ["sfx_notification_discord.ogg"]
	p.sfx_volume = -12
	p.is_destroy = true
	p.is_pickable = true
	p.scale = randf_range(0.10, 0.25)
	p.coll_mask = p.coll_layer + 0b001
	p.spawn_count_min = count
	p.spawn_count_max = count
	return p


## Waits until obj_count reaches `target`, or stops growing for 3 s (body cap).
func _spawned(target: int) -> void:
	var ps: RSPhysicsScene = RS.physic_scene
	var last := ps.obj_count
	var still_since := Time.get_ticks_msec()
	while ps.obj_count < target:
		await get_tree().process_frame
		if ps.obj_count != last:
			last = ps.obj_count
			still_since = Time.get_ticks_msec()
		elif Time.get_ticks_msec() - still_since > 3000:
			print("BENCH note: spawning stopped at %d of %d bodies" % [ps.obj_count, target])
			return


func _overlay_up() -> bool:
	return RS.overlay_active and is_instance_valid(RS.physic_scene) and RS.physic_scene.is_inside_tree()


func _chaos_visuals_on() -> void:
	var u: RSGoalUnlock = RS.goal_unlock
	u._show_speed_lines()
	u._show_snow(true) # with chaos mode's SNOW_BOOST


func _chaos_off() -> void:
	RS.goal_unlock.stop_now()
	var ps: RSPhysicsScene = RS.physic_scene
	ps.interpolate_gravity(ps.default_gravity)


func _clear_bodies() -> void:
	var ps: RSPhysicsScene = RS.physic_scene
	for b in ps.bodies.get_children():
		b.queue_free()
	await _until(func(): return ps.obj_count <= 0, 10.0)
	await get_tree().physics_frame


func _start_rec() -> void:
	_deltas = PackedFloat64Array()
	_phys = PackedFloat64Array()
	_last_us = 0
	_peak_bodies = 0
	_rec = true


func _record(seconds: float) -> void:
	_start_rec()
	await _wait(seconds)
	_rec = false


func _print_stats(tag: String, beans: int, bodies: int) -> void:
	var k := _deltas.size()
	if k == 0:
		print("BENCH %sbeans=%d bodies=%d frames=0" % [tag, beans, bodies])
		return
	var sorted := _deltas.duplicate()
	sorted.sort()
	var total := 0.0
	for d in _deltas:
		total += d
	var phys_total := 0.0
	var phys_max := 0.0
	for p in _phys:
		phys_total += p
		phys_max = maxf(phys_max, p)
	var p95: float = sorted[clampi(ceili(0.95 * k) - 1, 0, k - 1)]
	print("BENCH %sbeans=%d bodies=%d frames=%d avg_ms=%.2f p95_ms=%.2f max_ms=%.2f fps=%.1f phys_avg_ms=%.2f phys_max_ms=%.2f" % [
		tag, beans, bodies, k, total / k, p95, sorted[k - 1], 1000.0 * k / total, phys_total / k, phys_max])


func _save_viewport(path: String) -> String:
	await RenderingServer.frame_post_draw
	var img: Image = get_window().get_texture().get_image()
	if img == null or img.is_empty():
		return "the main viewport gave no image"
	DirAccess.make_dir_recursive_absolute(path.get_base_dir())
	var err := img.save_png(path)
	if err != OK:
		return "could not save %s (error %d)" % [path, err]
	print("BENCH saved %s (%dx%d, bodies=%d)" % [path, img.get_width(), img.get_height(), RS.physic_scene.obj_count])
	return ""


func _counts() -> PackedInt32Array:
	var raw := _arg("--counts=")
	if raw.is_empty():
		return COUNTS
	var out := PackedInt32Array()
	for s in raw.split(",", false):
		if not s.strip_edges().is_valid_int() or s.to_int() <= 0:
			return PackedInt32Array()
		out.append(s.to_int())
	return out


func _arg(prefix: String) -> String:
	for a in OS.get_cmdline_user_args():
		if a.begins_with(prefix):
			return a.trim_prefix(prefix)
	return ""


func _float_arg(prefix: String, default: float) -> float:
	var raw := _arg(prefix)
	return raw.to_float() if raw.is_valid_float() and raw.to_float() > 0.0 else default


func _wait(seconds: float) -> void:
	await get_tree().create_timer(seconds).timeout


func _until(cond: Callable, timeout_s: float) -> bool:
	var deadline := Time.get_ticks_msec() + int(timeout_s * 1000.0)
	while Time.get_ticks_msec() < deadline:
		if cond.call():
			return true
		await get_tree().process_frame
	return cond.call()


func _fail(why: String) -> void:
	_rec = false
	print("BENCH error: %s" % why)
	print("BENCH_FAIL")
	get_tree().quit(1)
