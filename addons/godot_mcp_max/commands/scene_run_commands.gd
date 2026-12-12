@tool
extends RefCounted
## Running the game from the editor: play_scene, stop_scene.
##
## Behaviour of Godot 4.7.2 that shapes these tools (verified in a headless
## editor):
## - EditorInterface.is_playing_scene() turns true as soon as the game
##   process is created; the game's debugger session starts about 0.1 s
##   later. play_scene waits for the session (GameSession).
## - With the editor setting run/auto_save/save_before_running (on by
##   default), play saves every modified scene first; a scene that was never
##   saved makes it open a "Save Scene As" file dialog, and playing the
##   current scene when it was never saved opens "Save scene before running"
##   and does not run. play_scene therefore saves the modified scenes that
##   have a path itself (when the setting is on), turns the setting off for
##   the moment of the play call so the editor never opens those dialogs, and
##   refuses mode "current" for a never-saved scene.
## - A script error in the game does not end it: the debugger breaks and the
##   game waits. Errors the game reports appear only in the debugger's Errors
##   tab (EditorUi.debugger_errors()).
## - A game that ends, or is killed from outside, is noticed by the editor
##   within about 0.2 s: is_playing_scene() turns false.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const GameProcess := preload("res://addons/godot_mcp_max/core/game_process.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const SceneCommands := preload("res://addons/godot_mcp_max/commands/scene_commands.gd")

const MODES: PackedStringArray = ["main", "current", "custom"]
const MAX_TIMEOUT: int = 120
const DEFAULT_TIMEOUT: int = 30
## How long play_scene watches a started game for an early exit or a stop at
## a script error.
const STARTUP_WATCH_SECONDS: float = 1.0
## The autoload name of the game bridge (see plugin.gd).
const BRIDGE_AUTOLOAD: String = "GodotMcpMaxBridge"
const STOP_TIMEOUT_SECONDS: float = 10.0
## How long a stop waits for the debugger to end a closed session.
const STOPPED_GRACE_MSEC: int = 3000
const SAVE_BEFORE_RUNNING: String = "run/auto_save/save_before_running"
## Set by internal.set_play_auto_save in tests, so they can try both values
## without changing the developer's editor settings: -1 reads the setting,
## 0 and 1 stand for false and true.
static var auto_save_override: int = -1

var _log_buffer: LogBuffer = null
var _session: GameSession = null


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


func register(router: CommandRouter) -> void:
	router.register("play_scene", play_scene)
	router.register("stop_scene", stop_scene)


# --- play_scene ------------------------------------------------------------


## Returns {"playing", "mode", "scene", "pid"?, "restarted",
## "saved_before_play", "not_saved"?, "exited_early"?, "stopped_at_error"?,
## "errors"?}.
## Godot 4.5 on macOS starts every game of an editor that runs from an .app
## bundle through Launch Services, which never reports a headless app as
## started: the editor waits 20 s and the run fails (editor_run.cpp,
## "Condition err is true"). Godot 4.6 starts headless games directly. On
## 4.5 a game whose run arguments hold --headless is therefore refused at
## once, with what to do instead. Returns null when the game can start.
static func bundled_headless_game_blocked() -> Errors.McpError:
	if OS.get_name() != "macOS":
		return null
	var version: Dictionary = Engine.get_version_info()
	if Params.whole(version.get("major", 0)) != 4 or Params.whole(version.get("minor", 0)) > 5:
		return null
	if not OS.get_executable_path().contains(".app/Contents/MacOS/"):
		return null
	var run_args: PackedStringArray = str(ProjectSettings.get_setting("editor/run/main_run_args", "")).split(" ", false)
	if not run_args.has("--headless"):
		return null
	return Errors.unsupported_version(
		"Godot %s on macOS cannot start a headless game from an editor that runs from an .app bundle: it launches the game through Launch Services, which never reports a headless app as started (fixed in Godot 4.6)." % str(version.get("string", "4.5")),
		"Use Godot 4.6 or newer, take --headless out of the project setting editor/run/main_run_args, or run the editor from a copy of the Godot executable outside the .app bundle.",
		{"needed": "4.6", "executable": OS.get_executable_path()}
	)


func play_scene(params: Dictionary) -> Variant:
	var mode_param: Variant = Params.optional_enum(params, "mode", "main", MODES)
	if mode_param is Errors.McpError:
		return mode_param
	var path_param: Variant = Params.optional_string(params, "path", "")
	if path_param is Errors.McpError:
		return path_param
	var restart_param: Variant = Params.optional_bool(params, "restart", false)
	if restart_param is Errors.McpError:
		return restart_param
	var timeout_param: Variant = Params.optional_int(params, "timeout_seconds", DEFAULT_TIMEOUT, 1, MAX_TIMEOUT)
	if timeout_param is Errors.McpError:
		return timeout_param
	var mode: String = mode_param
	var path_text: String = path_param
	var restart: bool = restart_param
	var timeout_seconds: int = timeout_param

	var scene: Variant = _scene_to_play(mode, path_text)
	if scene is Errors.McpError:
		return scene
	var scene_path: String = scene
	var blocked: Errors.McpError = bundled_headless_game_blocked()
	if blocked != null:
		return blocked

	var restarted: bool = false
	if EditorInterface.is_playing_scene():
		if not restart:
			return Errors.already_playing(
				"A game is already running (%s)." % playing_scene_path(),
				"Stop it with stop_scene, or pass restart: true to stop it and start again.",
				{"playing_scene": playing_scene_path()}
			)
		var stopped: Errors.McpError = await _stop_game()
		if stopped != null:
			return stopped
		restarted = true

	var saved: Array = []
	var not_saved: Array = []
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	var auto_save: bool = true
	if settings.has_setting(SAVE_BEFORE_RUNNING):
		auto_save = settings.get_setting(SAVE_BEFORE_RUNNING) == true
	if auto_save_override >= 0:
		auto_save = auto_save_override == 1
	if auto_save:
		var saved_result: Variant = await _save_modified_scenes()
		if saved_result is Errors.McpError:
			return saved_result
		saved = saved_result
	else:
		not_saved = SceneAccess.unsaved_scene_paths()

	if _session != null:
		_session.mark_run_start()
	var started_before: int = _session.started_count if _session != null else 0
	var breaked_before: int = _session.breaked_count if _session != null else 0
	# The editor's own save before running would open a file dialog for a
	# never-saved scene; the other scenes were saved above. (Under a test
	# override that turns saving off, the editor must not save either.)
	var suppress_editor_save: bool = settings.has_setting(SAVE_BEFORE_RUNNING) \
			and settings.get_setting(SAVE_BEFORE_RUNNING) == true \
			and (SceneAccess.has_unsaved_new_scene() or not auto_save)
	if suppress_editor_save:
		settings.set_setting(SAVE_BEFORE_RUNNING, false)
	match mode:
		"main":
			EditorInterface.play_main_scene()
		"current":
			EditorInterface.play_current_scene()
		_:
			EditorInterface.play_custom_scene(scene_path)
	if suppress_editor_save:
		settings.set_setting(SAVE_BEFORE_RUNNING, true)

	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + timeout_seconds * 1000
	var pid: int = -1
	var connected: bool = false
	while Time.get_ticks_msec() < deadline:
		if pid <= 0 and EditorInterface.is_playing_scene():
			pid = GameProcess.find_game_pid()
		if _session != null and _session.started_count > started_before:
			connected = true
			break
		if _session == null and EditorInterface.is_playing_scene():
			connected = true
			break
		if not EditorInterface.is_playing_scene():
			break
		await tree.process_frame
	if not connected and EditorInterface.is_playing_scene():
		await _stop_game()
		return Errors.timeout(
			"The game did not connect to the editor within %d s, so it was stopped." % timeout_seconds,
			"Pass a larger timeout_seconds for a slow start, and check the game's output in the editor.",
			{"scene": scene_path}
		)

	# Watch the first second for an early exit or a stop at a script error.
	var watch_until: int = Time.get_ticks_msec() + int(STARTUP_WATCH_SECONDS * 1000.0)
	while Time.get_ticks_msec() < watch_until and EditorInterface.is_playing_scene():
		if _session != null and _session.breaked_count > breaked_before:
			break
		await tree.process_frame
	# A game with the bridge greets the editor when its autoloads are ready.
	# That can come after the first second on a busy machine (seen on macOS
	# CI runners); wait for it, so the runtime tools answer as soon as this
	# call returns. A game without the bridge never greets: no wait.
	if _session != null and ProjectSettings.has_setting("autoload/" + BRIDGE_AUTOLOAD):
		var hello_until: int = mini(deadline, Time.get_ticks_msec() + GameSession.HELLO_WAIT_MSEC)
		while Time.get_ticks_msec() < hello_until and EditorInterface.is_playing_scene() and not _session.all_greeted():
			if _session.breaked_count > breaked_before:
				break
			await tree.process_frame
	if pid <= 0 and EditorInterface.is_playing_scene():
		pid = GameProcess.find_game_pid()

	var playing: bool = EditorInterface.is_playing_scene()
	var result: Dictionary = {
		"playing": playing,
		"mode": mode,
		"scene": scene_path,
		"restarted": restarted,
		"saved_before_play": saved,
	}
	if pid > 0 and playing:
		result["pid"] = pid
	if not not_saved.is_empty():
		result["not_saved"] = not_saved
	if not playing:
		result["exited_early"] = true
	elif _session != null and _session.breaked_count > breaked_before:
		result["stopped_at_error"] = true
	var errors: Array = _session.game_errors() if _session != null else []
	if not errors.is_empty():
		result["errors"] = errors
	return result


## The res:// path of the scene a mode plays, or an error.
## The scene the running game started with, as a res:// path. The editor
## reports the main scene the way project.godot stores it, which is often a
## uid:// (verified on Godot 4.7.2).
static func playing_scene_path() -> String:
	var playing: String = EditorInterface.get_playing_scene()
	if playing.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(playing)
		if id != ResourceUID.INVALID_ID and ResourceUID.has_id(id):
			return ResourceUID.get_id_path(id)
	return playing


static func _scene_to_play(mode: String, path_text: String) -> Variant:
	if mode != "custom" and not path_text.is_empty():
		return Errors.invalid_params(
			"path is only used with mode \"custom\".",
			"Pass mode: \"custom\" with path, or leave path out."
		)
	match mode:
		"main":
			var main: String = SceneCommands.main_scene_path()
			if main.is_empty():
				return Errors.invalid_params(
					"The project has no main scene.",
					"Set one with set_project_setting {\"name\": \"application/run/main_scene\", \"value\": \"res://main.tscn\"}, or play another scene with mode \"current\" or \"custom\"."
				)
			if not Paths.file_exists(main):
				return Errors.not_found(
					"The main scene %s does not exist." % main,
					"Set application/run/main_scene to an existing scene with set_project_setting.",
					{"path": main}
				)
			return main
		"current":
			var root: Node = SceneAccess.edited_root()
			if root == null:
				return Errors.no_scene_open(
					"No scene is open in the editor, so there is no current scene to play.",
					"Open one with open_scene, or use mode \"main\" or \"custom\"."
				)
			if root.scene_file_path.is_empty():
				return Errors.invalid_params(
					"The current scene has never been saved, so it cannot be played.",
					"Save it first with save_scene {\"save_as\": \"res://scenes/name.tscn\"}."
				)
			return root.scene_file_path
		_:
			if path_text.is_empty():
				return Errors.invalid_params(
					"path is required with mode \"custom\".",
					"Pass the scene to play, for example {\"mode\": \"custom\", \"path\": \"res://scenes/level.tscn\"}."
				)
			return SceneAccess.existing_scene_path(path_text)


## Saves every open scene that has a path and unsaved changes, and makes the
## scene that was current before current again. Returns the saved paths.
func _save_modified_scenes() -> Variant:
	var paths: Array = SceneAccess.unsaved_scene_paths()
	if paths.is_empty():
		return []
	var previous: Node = SceneAccess.edited_root()
	var previous_path: String = previous.scene_file_path if previous != null else ""
	# Save the current scene last, so the editor ends up where it started.
	if paths.has(previous_path):
		paths.erase(previous_path)
		paths.append(previous_path)
	var saved: Array = []
	for path: String in paths:
		var opened: Variant = await SceneAccess.open(path, _log_buffer)
		if opened is Errors.McpError:
			return opened
		var result: Variant = await SceneCommands.save_current(path)
		if result is Errors.McpError:
			return result
		saved.append(path)
	if not previous_path.is_empty() and SceneAccess.edited_root() != null and SceneAccess.edited_root().scene_file_path != previous_path:
		var back: Variant = await SceneAccess.open(previous_path, _log_buffer)
		if back is Errors.McpError:
			return back
	saved.sort()
	return saved


# --- stop_scene ------------------------------------------------------------


## Returns {"was_playing", "stopped": true} once the game process is gone.
func stop_scene(_params: Dictionary) -> Variant:
	var was_playing: bool = EditorInterface.is_playing_scene()
	if was_playing:
		var stopped: Errors.McpError = await _stop_game()
		if stopped != null:
			return stopped
	return {"was_playing": was_playing, "stopped": true}


## Stops the running game and waits until its process has ended.
func _stop_game() -> Errors.McpError:
	var pid: int = GameProcess.find_game_pid()
	EditorInterface.stop_playing_scene()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	var deadline: int = Time.get_ticks_msec() + int(STOP_TIMEOUT_SECONDS * 1000.0)
	var inactive_since: int = -1
	while Time.get_ticks_msec() < deadline:
		var session_done: bool = _session == null or not _session.any_active()
		# Wait until the debugger has also ended the session (see
		# GameSession.all_stopped), else a game started next is stopped by
		# it. Should a session never report its end, the stop goes on after
		# STOPPED_GRACE_MSEC.
		if session_done and _session != null and not _session.all_stopped():
			if inactive_since < 0:
				inactive_since = Time.get_ticks_msec()
			session_done = Time.get_ticks_msec() - inactive_since >= STOPPED_GRACE_MSEC
		if not EditorInterface.is_playing_scene() and session_done and not GameProcess.is_alive(pid):
			return null
		await tree.create_timer(0.05).timeout
	return Errors.timeout(
		"The game did not stop within %d s." % int(STOP_TIMEOUT_SECONDS),
		"Stop it from the editor's Stop button; its pid was %d." % pid if pid > 0 else "Stop it from the editor's Stop button.",
		{"pid": pid}
	)
