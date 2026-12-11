@tool
extends RefCounted
## Runtime tools: the editor half of the commands that run inside the game
## (runtime/game_commands.gd), through GameSession.call_game(), plus
## get_editor_performance, which samples the editor itself.
##
## Every game tool takes an optional instance (default 0): with Run Multiple
## Instances, the index of the game among the running ones.
##
## execute_game_script builds the same wrapper as execute_editor_script and
## checks it with the editor's GDScript diagnostics before the game sees it:
## a parse error inside the game would stop the game in the debugger. A
## runtime error in the code stops the game too (the engine breaks on every
## script error while a debugger is attached); when the stopped stack runs
## through the code, the call lets the game continue (EditorUi
## .debugger_continue) and reports the error, with resumed_after_error set.
## A breakpoint or a stop elsewhere is reported as game_paused.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const GdDiagnostics := preload("res://addons/godot_mcp_max/core/gd_diagnostics.gd")
const EditorScriptCommands := preload("res://addons/godot_mcp_max/commands/editor_script_commands.gd")
const ScreenshotCommands := preload("res://addons/godot_mcp_max/commands/screenshot_commands.gd")
const ProjectCommands := preload("res://addons/godot_mcp_max/commands/project_commands.gd")
const PerformanceMonitors := preload("res://addons/godot_mcp_max/runtime/performance_monitors.gd")

const MAX_INSTANCE: int = 63
const CALL_TIMEOUT_MS: int = 10000
const MARGIN_MS: int = 5000
const EXEC_PATH_PREFIX: String = "res://.godot/mcp_max/exec/game_snippet_"
const CAPTURE_DIR: String = "res://.godot/mcp_max/captures"
const RECORDING_DIR: String = "res://.godot/mcp_max/recordings"
const KEEP_FOLDERS: int = 5
const DEFAULT_MAX_SIZE: int = 1280
const MAX_SIZE: int = 4096
## Methods that pass through to the game unchanged, with their timeouts.
const PASS_THROUGH: Dictionary[String, int] = {
	"get_game_scene_tree": CALL_TIMEOUT_MS,
	"get_game_node_properties": CALL_TIMEOUT_MS,
	"batch_get_properties": CALL_TIMEOUT_MS,
	"set_game_node_property": CALL_TIMEOUT_MS,
	"find_nodes_by_script": CALL_TIMEOUT_MS,
	"get_autoload": CALL_TIMEOUT_MS,
}

var _session: GameSession = null
var _diagnostics: GdDiagnostics = null
var _counter: int = 0


func _init(session: GameSession, diagnostics: GdDiagnostics) -> void:
	_session = session
	_diagnostics = diagnostics


func register(router: CommandRouter) -> void:
	for method: String in PASS_THROUGH:
		router.register(method, _pass_through.bind(method))
	router.register("execute_game_script", execute_game_script)
	router.register("wait_for_node", wait_for_node)
	router.register("get_performance_monitors", get_performance_monitors)
	router.register("get_editor_performance", get_editor_performance)
	router.register("get_game_screenshot", get_game_screenshot)
	router.register("capture_frames", capture_frames)
	router.register("record_frames", record_frames)
	router.register("monitor_properties", monitor_properties)
	router.register("watch_signals", watch_signals)
	router.register("set_game_speed", set_game_speed)
	router.register("find_ui_elements", find_ui_elements)
	router.register("click_button_by_text", click_button_by_text)
	router.register("find_nearby_nodes", find_nearby_nodes)
	router.register("navigate_to", navigate_to)
	router.register("move_to", move_to)


## The instance parameter, or an error.
static func _instance(params: Dictionary) -> Variant:
	return Params.optional_int(params, "instance", 0, 0, MAX_INSTANCE)


static func _without_instance(params: Dictionary) -> Dictionary:
	var out: Dictionary = params.duplicate()
	out.erase("instance")
	return out


func _call(method: String, params: Dictionary, timeout_ms: int, on_break: Callable = Callable(), keep_partial: bool = false) -> Variant:
	var instance: Variant = _instance(params)
	if instance is Errors.McpError:
		return instance
	return await _session.call_game(method, _without_instance(params), timeout_ms, Params.whole(instance), on_break, keep_partial)


func _pass_through(params: Dictionary, method: String) -> Variant:
	return await _call(method, params, PASS_THROUGH[method])


func wait_for_node(params: Dictionary) -> Variant:
	var timeout: Variant = Params.optional_int(params, "timeout_ms", 5000, 0, 60000)
	if timeout is Errors.McpError:
		return timeout
	return await _call("wait_for_node", params, Params.whole(timeout) + MARGIN_MS)


func get_performance_monitors(params: Dictionary) -> Variant:
	var samples: Variant = Params.optional_int(params, "samples", 1, 1, PerformanceMonitors.MAX_SAMPLES)
	if samples is Errors.McpError:
		return samples
	return await _call("get_performance_monitors", params, CALL_TIMEOUT_MS + Params.whole(samples) * 100)


# --- live observation --------------------------------------------------------------


## Returns the game's result, or the samples that arrived before the game
## stopped, with ended_by game_exited, game_paused or timeout.
func monitor_properties(params: Dictionary) -> Variant:
	var timeout: int = CALL_TIMEOUT_MS + 60000
	if params.get("duration_ms") is int or params.get("duration_ms") is float:
		timeout = CALL_TIMEOUT_MS + clampi(int(Params.num(params["duration_ms"])), 0, 60000) * 2
	if params.get("frames") is int or params.get("frames") is float:
		var frames: int = clampi(int(Params.num(params["frames"])), 0, 3600) * maxi(1, int(Params.num(params.get("interval_frames", 1))))
		timeout = CALL_TIMEOUT_MS + mini(frames, 36000) * 67
	var result: Variant = await _call("monitor_properties", params, timeout, Callable(), true)
	var partial: Dictionary = result if result is Dictionary else {}
	if partial.get("$partial") == true:
		var body: Dictionary = partial["body"]
		var err: Errors.McpError = partial["error"]
		return {
			"samples": body.get("samples", []),
			"summary": body.get("summary", []),
			"truncated": body.get("truncated", false),
			"ended_by": partial["ended_by"],
			"error": err.to_dict(),
		}
	return result


## Returns the game's result, or the events that arrived before the game
## stopped, with ended_by game_exited, game_paused or timeout.
func watch_signals(params: Dictionary) -> Variant:
	var duration: int = 5000
	if params.get("duration_ms") is int or params.get("duration_ms") is float:
		duration = clampi(int(Params.num(params["duration_ms"])), 0, 60000)
	var result: Variant = await _call("watch_signals", params, CALL_TIMEOUT_MS + duration * 2, Callable(), true)
	var partial: Dictionary = result if result is Dictionary else {}
	if partial.get("$partial") == true:
		var body: Dictionary = partial["body"]
		var err: Errors.McpError = partial["error"]
		return {
			"events": body.get("events", []),
			"counts": body.get("counts", {}),
			"truncated": body.get("truncated", false),
			"ended_by": partial["ended_by"],
			"error": err.to_dict(),
		}
	return result


func set_game_speed(params: Dictionary) -> Variant:
	return await _call("set_game_speed", params, CALL_TIMEOUT_MS)


# --- UI and world interaction -----------------------------------------------------


static func _number(params: Dictionary, key: String, default: int, max_value: int) -> int:
	if params.get(key) is int or params.get(key) is float:
		return clampi(int(Params.num(params[key])), 0, max_value)
	return default


func find_ui_elements(params: Dictionary) -> Variant:
	return await _call("find_ui_elements", params, CALL_TIMEOUT_MS)


func click_button_by_text(params: Dictionary) -> Variant:
	return await _call("click_button_by_text", params, CALL_TIMEOUT_MS + _number(params, "wait_ms", 0, 60000))


func find_nearby_nodes(params: Dictionary) -> Variant:
	return await _call("find_nearby_nodes", params, CALL_TIMEOUT_MS)


## A navigation that ends early (game exited or paused) returns the last
## position the game reported, with ended_by and error.
func navigate_to(params: Dictionary) -> Variant:
	var timeout: int = CALL_TIMEOUT_MS + MARGIN_MS + _number(params, "timeout_ms", 15000, 120000)
	return _navigation_result(await _call("navigate_to", params, timeout, Callable(), true))


func move_to(params: Dictionary) -> Variant:
	var timeout: int = CALL_TIMEOUT_MS
	if params.get("mode") == "input":
		timeout += MARGIN_MS + _number(params, "timeout_ms", 15000, 120000)
	return _navigation_result(await _call("move_to", params, timeout, Callable(), true))


static func _navigation_result(result: Variant) -> Variant:
	var partial: Dictionary = result if result is Dictionary else {}
	if partial.get("$partial") != true:
		return result
	var body: Dictionary = partial["body"]
	var err: Errors.McpError = partial["error"]
	var out: Dictionary = {"arrived": false, "ended_by": partial["ended_by"], "error": err.to_dict(), "held": []}
	for key: String in ["position", "distance_left", "method", "duration_ms"]:
		if body.has(key):
			out[key] = body[key]
	return out


# --- execute_game_script -------------------------------------------------------


## Returns {"returned", "output", "errors", "warnings", "duration_ms",
## "resumed_after_error"?}.
func execute_game_script(params: Dictionary) -> Variant:
	var code_param: Variant = params.get("code")
	if not code_param is String:
		return Errors.invalid_params("code is required: the body of a GDScript function, as a string.")
	var code: String = code_param
	if code.strip_edges().is_empty():
		return Errors.invalid_params("code is empty: pass the body of a GDScript function.")
	if code.to_utf8_buffer().size() > EditorScriptCommands.MAX_CODE_BYTES:
		return Errors.invalid_params("code is larger than %d bytes." % EditorScriptCommands.MAX_CODE_BYTES)
	var timeout_param: Variant = Params.optional_int(params, "timeout_ms", EditorScriptCommands.DEFAULT_TIMEOUT_MS, 1, EditorScriptCommands.MAX_TIMEOUT_MS)
	if timeout_param is Errors.McpError:
		return timeout_param
	var instance: Variant = _instance(params)
	if instance is Errors.McpError:
		return instance
	var timeout_ms: int = timeout_param
	if _session.active_sessions().is_empty() and not EditorInterface.is_playing_scene():
		return Errors.make(Errors.GAME_NOT_RUNNING, "No game is running.", "Start one with play_scene, then call this tool again.")

	_counter += 1
	var path: String = "%s%d_%d.gd" % [EXEC_PATH_PREFIX, Time.get_ticks_usec(), _counter]
	var wrapped: Dictionary = EditorScriptCommands._wrap(code)
	var source: String = wrapped["source"]
	var offset: int = wrapped["offset"]
	var line_count: int = wrapped["line_count"]
	var indent: int = wrapped["indent"]
	var diagnosis: Dictionary = await _diagnostics.diagnose(path, source)
	if diagnosis.get("valid") == false:
		var diagnosed: Array = diagnosis.get("errors", [])
		return EditorScriptCommands._compile_error(diagnosed, offset, line_count, indent)

	var resumed: Array[int] = [0]
	var on_break: Callable = func(session_id: int, info: Dictionary) -> bool:
		if info.get("can_continue") != false:
			return false
		var stack: Array = info.get("stack", [])
		var running: Array = info.get("exec_paths", [])
		for frame: Variant in stack:
			var entry: Dictionary = frame if frame is Dictionary else {}
			if running.has(str(entry.get("file", ""))):
				resumed[0] += 1
				GameSession.continue_game(_session.get_session(session_id))
				return true
		return false
	var result: Variant = await _session.call_game("execute_game_script", {
		"source": source,
		"offset": offset,
		"timeout_ms": timeout_ms,
	}, timeout_ms + MARGIN_MS, Params.whole(instance), on_break)
	if result is Errors.McpError:
		var err: Errors.McpError = result
		if resumed[0] > 0 and err.data is Dictionary:
			var data: Dictionary = err.data
			data["resumed_after_error"] = true
		return err
	var out: Dictionary = result
	if out.has("compile_errors"):
		var compile_errors: Array = out["compile_errors"]
		return EditorScriptCommands._compile_error(compile_errors, offset, line_count, indent)
	if resumed[0] > 0:
		out["resumed_after_error"] = true
	return out


# --- performance -------------------------------------------------------------


## Returns {"monitors", "frames", "headless", "custom_monitors",
## "open_scenes", "godot_version"}.
func get_editor_performance(params: Dictionary) -> Variant:
	var checked: Variant = PerformanceMonitors.sampling_params(params)
	if checked is Errors.McpError:
		return checked
	var setup: Dictionary = checked
	var names: PackedStringArray = setup["names"]
	var samples: int = setup["samples"]
	var result: Dictionary = await PerformanceMonitors.sample_monitors(names, samples)
	result["headless"] = DisplayServer.get_name() == "headless"
	var scenes: Array = []
	for path: String in EditorInterface.get_open_scenes():
		scenes.append(path)
	result["open_scenes"] = scenes
	result["godot_version"] = ProjectCommands.godot_version_string()
	return result


# --- pixels ------------------------------------------------------------------


## Returns {"path", "absolute_path", "width", "height", "original_width",
## "original_height", "frame"}.
func get_game_screenshot(params: Dictionary) -> Variant:
	var max_size: Variant = Params.optional_int(params, "max_size", DEFAULT_MAX_SIZE, 1, MAX_SIZE)
	if max_size is Errors.McpError:
		return max_size
	var save_path: Variant = ScreenshotCommands.save_path_param(params)
	if save_path is Errors.McpError:
		return save_path
	var shot: Variant = await _call("get_game_screenshot", {"instance": params.get("instance")}, 30000)
	if shot is Errors.McpError:
		return shot
	var info: Dictionary = shot
	var file: String = str(info.get("file", ""))
	var tmp: String = ProjectSettings.globalize_path(ScreenshotCommands.TMP_DIR)
	if not file.simplify_path().begins_with(tmp + "/"):
		return Errors.internal("The game wrote its screenshot outside %s." % tmp)
	var image: Image = Image.new()
	var err: Error = image.load(file)
	DirAccess.remove_absolute(file)
	if err != OK or image.is_empty():
		return Errors.internal("The game's screenshot could not be read (%s)." % error_string(err))
	var result: Variant = await ScreenshotCommands.finish(image, Params.whole(max_size), str(save_path), "game")
	if result is Dictionary:
		var out: Dictionary = result
		out["frame"] = info.get("frame")
	return result


## Returns {"folder", "frames": [{"index", "frame", "time_ms", "path",
## "absolute_path", "width", "height"}]}.
func capture_frames(params: Dictionary) -> Variant:
	var count: Variant = Params.optional_int(params, "count", 4, 1, 30)
	if count is Errors.McpError:
		return count
	var interval: Variant = Params.optional_int(params, "interval_frames", 10, 1, 120)
	if interval is Errors.McpError:
		return interval
	var timeout_ms: int = mini(300000, 30000 + Params.whole(count) * Params.whole(interval) * 50)
	var result: Variant = await _call("capture_frames", params, timeout_ms)
	if not result is Errors.McpError:
		prune_folders(CAPTURE_DIR, KEEP_FOLDERS)
	return result


## Returns {"folder", "absolute_folder", "frames", "fps", "duration_ms",
## "dropped_frames"}.
func record_frames(params: Dictionary) -> Variant:
	var duration: Variant = Params.optional_int(params, "duration_ms", 2000, 1, 30000)
	if duration is Errors.McpError:
		return duration
	var result: Variant = await _call("record_frames", params, Params.whole(duration) + 60000)
	if not result is Errors.McpError:
		prune_folders(RECORDING_DIR, KEEP_FOLDERS)
	return result


## Deletes all but the newest keep folders in dir (newest by name, which
## starts with the time in milliseconds).
static func prune_folders(dir: String, keep: int) -> void:
	if not DirAccess.dir_exists_absolute(ProjectSettings.globalize_path(dir)):
		return
	var names: PackedStringArray = DirAccess.get_directories_at(dir)
	var sorted: Array = Array(names)
	sorted.sort_custom(func(a: String, b: String) -> bool: return a.naturalnocasecmp_to(b) < 0)
	for i: int in maxi(0, sorted.size() - keep):
		remove_tree(ProjectSettings.globalize_path(dir.path_join(str(sorted[i]))))


## Removes a folder and everything in it (absolute path).
static func remove_tree(absolute: String) -> void:
	for sub: String in DirAccess.get_directories_at(absolute):
		remove_tree(absolute.path_join(sub))
	for file: String in DirAccess.get_files_at(absolute):
		DirAccess.remove_absolute(absolute.path_join(file))
	DirAccess.remove_absolute(absolute)
