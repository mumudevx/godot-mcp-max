extends RefCounted
## Pixels of the running game: get_game_screenshot, capture_frames and
## record_frames, game side.
##
## A frame is read from the root viewport's texture after
## RenderingServer.frame_post_draw. A game started with --headless draws
## nothing (the dummy renderer has no texture to read, and reading it logs an
## engine error), so these commands refuse it with headless_game before
## touching the texture.
##
## A window that cannot draw (minimised, or covered on macOS, where the
## engine skips drawing a window whose occlusion state is not visible) still
## processes frames but never emits frame_post_draw. Verified on Godot 4.7.2
## (macOS): a minimised game window, and one fully covered by another
## application's window (two windowed test games opened at the same place),
## report DisplayServer.window_can_draw() false and draw nothing while their
## frames go on. grab() therefore waits at most STALL_MSEC for such a window
## to become drawable and then for a drawn frame, and gives up with
## game_not_drawing instead of waiting for a draw that never comes.
##
## Test hook: with GODOT_MCP_MAX_TEST=1 and GODOT_MCP_MAX_TEST_SCREENSHOT set
## to "generated" (the game inherits both from the editor), a generated image
## that changes with the frame number stands in for the game's pixels, so the
## file and image pipeline can be exercised headless. Set to "stalled", the
## game behaves like a window that stopped drawing.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")

const HEADLESS_GAME: String = Errors.HEADLESS_GAME
const GAME_NOT_DRAWING: String = Errors.GAME_NOT_DRAWING
## How long grab() waits for a drawn frame.
const STALL_MSEC: int = 2000
const TEST_ENV: String = "GODOT_MCP_MAX_TEST"
const TEST_IMAGE_ENV: String = "GODOT_MCP_MAX_TEST_SCREENSHOT"
const TMP_DIR: String = "res://.godot/mcp_max/tmp"
const CAPTURE_DIR: String = "res://.godot/mcp_max/captures"
const RECORDING_DIR: String = "res://.godot/mcp_max/recordings"
const MAX_SIZE: int = 4096
const CAPTURE_MAX_COUNT: int = 30
const CAPTURE_MAX_INTERVAL: int = 120
const RECORD_MAX_MS: int = 30000
const RECORD_MAX_FPS: int = 60
## Frames of record_frames waiting to be written at most.
const MAX_PENDING_WRITES: int = 16

var _counter: int = 0
## Engine frame in which the latest grab() read its frame.
var last_grab_frame: int = 0


static func generated_mode() -> bool:
	return OS.get_environment(TEST_ENV) == "1" and OS.get_environment(TEST_IMAGE_ENV) == "generated"


static func stalled_mode() -> bool:
	return OS.get_environment(TEST_ENV) == "1" and OS.get_environment(TEST_IMAGE_ENV) == "stalled"


static func not_drawing_error(waited_ms: int, can_draw: bool) -> Errors.McpError:
	var message: String = "The game window is not drawing frames: it cannot draw now (minimised, hidden or covered by other windows)."
	if can_draw:
		message = "The game window drew no frame within %d ms although the game is running (it may be covered by other windows, or the system is throttling it)." % waited_ms
	return Errors.make(
		GAME_NOT_DRAWING,
		message,
		"Show the game window (un-minimise it, or move the windows that cover it away) and try again. On macOS a window that is minimised or fully covered stops drawing.",
		{"can_draw": can_draw, "waited_ms": waited_ms}
	)


static func headless_error() -> Errors.McpError:
	return Errors.make(
		HEADLESS_GAME,
		"The game runs headless (--headless), so it draws nothing to capture.",
		"Run the game with a window: remove --headless from the run arguments (Project Settings > Editor > Run > Main Run Args) and play it again.",
		{"display_server": DisplayServer.get_name()}
	)


## Waits for the next drawn frame and returns its pixels (RGBA8), or an error.
## Called during a frame's processing, the next drawn frame is that frame.
## In generated mode a new frame is waited for unless next_frame is false.
func grab(next_frame: bool = true) -> Variant:
	var main_loop: SceneTree = Engine.get_main_loop() as SceneTree
	if generated_mode():
		if next_frame:
			await main_loop.process_frame
		last_grab_frame = Engine.get_process_frames()
		return generated_image(640, 360, last_grab_frame)
	if stalled_mode():
		var started_stalled: int = Time.get_ticks_msec()
		while Time.get_ticks_msec() - started_stalled < STALL_MSEC:
			await main_loop.process_frame
		return not_drawing_error(Time.get_ticks_msec() - started_stalled, true)
	if DisplayServer.get_name() == "headless":
		return headless_error()
	if not DisplayServer.window_can_draw():
		# Covered or minimised now; a window that is uncovered soon draws again.
		var started_hidden: int = Time.get_ticks_msec()
		while not DisplayServer.window_can_draw() and Time.get_ticks_msec() - started_hidden < STALL_MSEC:
			await main_loop.process_frame
		if not DisplayServer.window_can_draw():
			return not_drawing_error(Time.get_ticks_msec() - started_hidden, false)
	# The frame is read in frame_post_draw, right after it was drawn; the wait
	# runs frame by frame so a window that stops drawing is noticed.
	var holder: Dictionary = {"image": null, "frame": 0}
	var root: Window = main_loop.root
	var on_drawn: Callable = func() -> void:
		if holder["image"] == null:
			holder["image"] = root.get_texture().get_image()
			holder["frame"] = Engine.get_process_frames()
	RenderingServer.frame_post_draw.connect(on_drawn)
	var started: int = Time.get_ticks_msec()
	while holder["image"] == null and Time.get_ticks_msec() - started < STALL_MSEC:
		await main_loop.process_frame
	RenderingServer.frame_post_draw.disconnect(on_drawn)
	if holder["image"] == null:
		return not_drawing_error(Time.get_ticks_msec() - started, DisplayServer.window_can_draw())
	var image: Image = holder["image"]
	last_grab_frame = holder["frame"]
	if image == null or image.is_empty():
		return Errors.internal("The game's viewport returned no image.", "The game window may be minimised; show it and retry.")
	if image.get_format() != Image.FORMAT_RGBA8:
		image.convert(Image.FORMAT_RGBA8)
	return image


## A deterministic test image: a gradient with a white square that moves with
## frame.
static func generated_image(width: int, height: int, frame: int) -> Image:
	var image: Image = Image.create_empty(width, height, false, Image.FORMAT_RGBA8)
	image.fill(Color(0.1, 0.2, 0.3, 1.0))
	for y: int in range(0, height, 4):
		image.fill_rect(Rect2i(0, y, width, 4), Color(0.1, float(y) / height, 0.3, 1.0))
	var side: int = roundi(height / 6.0)
	var x: int = (frame * 7) % maxi(1, width - side)
	image.fill_rect(Rect2i(x, roundi(height / 3.0), side, side), Color.WHITE)
	return image


static func scaled(image: Image, max_size: int, fast: bool = false) -> Image:
	var size: Vector2i = image.get_size()
	var longest: int = maxi(size.x, size.y)
	if longest > max_size:
		var factor: float = float(max_size) / float(longest)
		image.resize(maxi(1, roundi(size.x * factor)), maxi(1, roundi(size.y * factor)), Image.INTERPOLATE_BILINEAR if fast else Image.INTERPOLATE_LANCZOS)
	return image


func _stamp() -> String:
	_counter += 1
	return "%d_%d_%d" % [int(Time.get_unix_time_from_system() * 1000.0), OS.get_process_id(), _counter]


## Returns {"file" (absolute path of a full-size PNG in .godot/mcp_max/tmp/),
## "width", "height", "frame"}. The editor scales it and removes the file.
func screenshot(_params: Dictionary) -> Variant:
	var grabbed: Variant = await grab()
	if grabbed is Errors.McpError:
		return grabbed
	var image: Image = grabbed
	var dir: String = ProjectSettings.globalize_path(TMP_DIR)
	var made: Error = DirAccess.make_dir_recursive_absolute(dir)
	if made != OK:
		return Errors.internal("Could not create %s: %s." % [dir, error_string(made)])
	var file: String = dir.path_join("game_screenshot_%s.png" % _stamp())
	var err: Error = image.save_png(file)
	if err != OK:
		return Errors.internal("Could not write %s: %s." % [file, error_string(err)])
	return {"file": file, "width": image.get_width(), "height": image.get_height(), "frame": last_grab_frame}


## Returns {"folder", "frames": [{"index", "frame", "time_ms", "path",
## "absolute_path", "width", "height"}]}.
func capture_frames(params: Dictionary) -> Variant:
	var count: Variant = Params.optional_int(params, "count", 4, 1, CAPTURE_MAX_COUNT)
	if count is Errors.McpError:
		return count
	var interval: Variant = Params.optional_int(params, "interval_frames", 10, 1, CAPTURE_MAX_INTERVAL)
	if interval is Errors.McpError:
		return interval
	var max_size: Variant = Params.optional_int(params, "max_size", 640, 1, MAX_SIZE)
	if max_size is Errors.McpError:
		return max_size
	if not generated_mode() and not stalled_mode() and DisplayServer.get_name() == "headless":
		return headless_error()
	var folder: String = "%s/%s" % [CAPTURE_DIR, _stamp()]
	var made: Error = DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(folder))
	if made != OK:
		return Errors.internal("Could not create %s: %s." % [folder, error_string(made)])
	var main_loop: SceneTree = Engine.get_main_loop() as SceneTree
	var frames: Array = []
	var started: int = -1
	var next_frame: int = -1
	for i: int in Params.whole(count):
		# Frames are exactly interval apart: wait for the frame interval after
		# the previous grab, then take the one drawn in that frame (grab()
		# waits for that frame's frame_post_draw).
		var grabbed: Variant = null
		if i == 0:
			grabbed = await grab()
		else:
			while Engine.get_process_frames() < next_frame:
				await main_loop.process_frame
			grabbed = await grab(false)
		if grabbed is Errors.McpError:
			return grabbed
		# Frame and time of the grab itself, before the PNG is written.
		var frame_number: int = last_grab_frame
		next_frame = frame_number + Params.whole(interval)
		var now: int = Time.get_ticks_msec()
		if started < 0:
			started = now
		var frame_image: Image = grabbed
		var image: Image = scaled(frame_image, Params.whole(max_size))
		var path: String = "%s/frame_%02d.png" % [folder, i]
		var absolute: String = ProjectSettings.globalize_path(path)
		var err: Error = image.save_png(absolute)
		if err != OK:
			return Errors.internal("Could not write %s: %s." % [path, error_string(err)])
		frames.append({
			"index": i,
			"frame": frame_number,
			"time_ms": now - started,
			"path": path,
			"absolute_path": absolute,
			"width": image.get_width(),
			"height": image.get_height(),
		})
	return {"folder": folder, "frames": frames}


## Returns {"folder", "absolute_folder", "frames", "fps", "duration_ms",
## "dropped_frames"}.
func record_frames(params: Dictionary) -> Variant:
	var duration: Variant = Params.optional_int(params, "duration_ms", 2000, 1, RECORD_MAX_MS)
	if duration is Errors.McpError:
		return duration
	var fps: Variant = Params.optional_int(params, "fps", 10, 1, RECORD_MAX_FPS)
	if fps is Errors.McpError:
		return fps
	var max_size: Variant = Params.optional_int(params, "max_size", 640, 1, MAX_SIZE)
	if max_size is Errors.McpError:
		return max_size
	if not generated_mode() and not stalled_mode() and DisplayServer.get_name() == "headless":
		return headless_error()
	var folder: String = "%s/%s" % [RECORDING_DIR, _stamp()]
	var absolute_folder: String = ProjectSettings.globalize_path(folder)
	var made: Error = DirAccess.make_dir_recursive_absolute(absolute_folder)
	if made != OK:
		return Errors.internal("Could not create %s: %s." % [folder, error_string(made)])
	var duration_ms: int = Params.whole(duration)
	var rate: int = Params.whole(fps)
	var expected: int = maxi(1, floori(duration_ms * rate / 1000.0))
	var step_ms: float = 1000.0 / rate
	var written: int = 0
	var dropped: int = 0
	var slot: int = 0
	# PNG encoding runs on worker threads, so the game's frames (and the
	# slots) are not held up by it; only reading the frame happens here.
	var tasks: Array[int] = []
	var outcomes: Array[Dictionary] = []
	var main_loop: SceneTree = Engine.get_main_loop() as SceneTree
	var started: int = Time.get_ticks_msec()
	while slot < expected:
		while _pending_tasks(tasks) >= MAX_PENDING_WRITES:
			await main_loop.process_frame
		var grabbed: Variant = await grab()
		if grabbed is Errors.McpError:
			await _finish_tasks(tasks)
			return grabbed
		var elapsed: float = float(Time.get_ticks_msec() - started)
		if elapsed + 0.5 < slot * step_ms:
			continue
		# Slots that passed while the game was busy are dropped.
		var due: int = mini(expected - 1, floori(elapsed / step_ms))
		if due > slot:
			dropped += due - slot
			slot = due
		written += 1
		var outcome: Dictionary = {"error": OK}
		outcomes.append(outcome)
		tasks.append(WorkerThreadPool.add_task(_write_frame.bind(grabbed, Params.whole(max_size), absolute_folder.path_join("frame_%05d.png" % written), outcome)))
		slot += 1
	await _finish_tasks(tasks)
	for outcome: Dictionary in outcomes:
		var err: Error = outcome["error"]
		if err != OK:
			return Errors.internal("Could not write a frame into %s: %s." % [folder, error_string(err)])
	return {
		"folder": folder,
		"absolute_folder": absolute_folder,
		"frames": written,
		"fps": rate,
		"duration_ms": duration_ms,
		"dropped_frames": dropped,
	}


## Scales and writes one recorded frame (on a worker thread).
static func _write_frame(image: Image, max_size: int, path: String, outcome: Dictionary) -> void:
	var frame: Image = scaled(image, max_size, true)
	outcome["error"] = frame.save_png(path)


static func _pending_tasks(tasks: Array[int]) -> int:
	var count: int = 0
	for task: int in tasks:
		if not WorkerThreadPool.is_task_completed(task):
			count += 1
	return count


## Waits (frame by frame) until every write is done, then releases the tasks.
static func _finish_tasks(tasks: Array[int]) -> void:
	var main_loop: SceneTree = Engine.get_main_loop() as SceneTree
	while _pending_tasks(tasks) > 0:
		await main_loop.process_frame
	for task: int in tasks:
		WorkerThreadPool.wait_for_task_completion(task)
	tasks.clear()
