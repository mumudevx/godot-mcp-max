@tool
extends RefCounted
## reload_project and reload_plugin.
##
## reload_project without restart rescans the project files, waits for the
## scan and any reimport, then reloads open scenes whose file changed on disk
## (core/scene_disk_state.gd) and open script tabs whose file differs from
## their buffer; scenes and scripts with unsaved edits are kept and listed.
##
## reload_project with restart uses EditorInterface.restart_editor(false),
## from a helper node outside the plugin (see RESTARTER_SOURCE).
## The editor then restarts itself with the arguments of
## Main::get_forwardable_cli_arguments(), which on Godot 4.7.2 do not
## include --headless or --lsp-port: a headless editor would come back with
## a window, and on macOS (a bundled executable without --headless) it would
## be started through the app bundle. The plugin therefore adds those two
## arguments back from the real command line (core/launch_args.gd) with
## OS.set_restart_on_exit(). The new editor is a new process (new pid) that
## inherits the environment. The call answers before the editor quits; the
## server waits for the new editor's endpoint file and connection.
##
## reload_plugin answers first, then disables and enables this plugin with
## EditorInterface.set_plugin_enabled() from a helper node that is not part
## of the plugin (see make_reloader()). The connection drops; the server
## reconnects with the token of the new plugin instance.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ScriptTabs := preload("res://addons/godot_mcp_max/core/script_tabs.gd")
const ScriptFiles := preload("res://addons/godot_mcp_max/core/script_files.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const LaunchArgs := preload("res://addons/godot_mcp_max/core/launch_args.gd")
const GdDiagnostics := preload("res://addons/godot_mcp_max/core/gd_diagnostics.gd")
const SceneDiskState := preload("res://addons/godot_mcp_max/core/scene_disk_state.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const EditorCommands := preload("res://addons/godot_mcp_max/commands/editor_commands.gd")

const SCAN_TIMEOUT_MSEC: int = 120000
## Arguments that must survive a restart; with the number of values each
## takes.
const KEEP_ON_RESTART: Dictionary[String, int] = {"--headless": 0, "--lsp-port": 1}

var _log_buffer: LogBuffer = null
var _diagnostics: GdDiagnostics = null
var _scenes: SceneDiskState = null
var _editor_commands: EditorCommands = null
var _plugin_version: String = ""
var _dialogs_before_restart: Array[Window] = []


func _init(log_buffer: LogBuffer, diagnostics: GdDiagnostics, scenes: SceneDiskState, editor_commands: EditorCommands, plugin_version: String) -> void:
	_log_buffer = log_buffer
	_diagnostics = diagnostics
	_scenes = scenes
	_editor_commands = editor_commands
	_plugin_version = plugin_version


func register(router: CommandRouter) -> void:
	router.register("reload_project", reload_project)
	router.register("reload_plugin", reload_plugin)
	router.register("reload_plugin_result", reload_plugin_result)
	router.register("restart_status", restart_status)


# --- reload_project --------------------------------------------------------------


func reload_project(params: Dictionary) -> Variant:
	var restart: Variant = Params.optional_bool(params, "restart", false)
	if restart is Errors.McpError:
		return restart
	var save: Variant = Params.optional_bool(params, "save", false)
	if save is Errors.McpError:
		return save
	var discard: Variant = Params.optional_bool(params, "discard_unsaved", false)
	if discard is Errors.McpError:
		return discard
	if restart == true:
		var save_first: bool = save == true
		var drop: bool = discard == true
		return await _restart(save_first, drop)
	if save == true or discard == true:
		return Errors.invalid_params("save and discard_unsaved only apply with restart: true.")
	return await _rescan()


func _rescan() -> Variant:
	var started: int = Time.get_ticks_msec()
	_scenes.observe()
	var efs: EditorFileSystem = EditorInterface.get_resource_filesystem()
	var reloaded_resources: PackedStringArray = PackedStringArray()
	var on_reload: Callable = func(files: PackedStringArray) -> void:
		reloaded_resources.append_array(files)
	efs.resources_reload.connect(on_reload)
	var dialogs_before: Array[Window] = EditorUi.visible_dialogs()
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	efs.scan()
	await tree.process_frame
	var deadline: int = started + SCAN_TIMEOUT_MSEC
	while EditorFiles.is_busy(efs):
		if Time.get_ticks_msec() > deadline:
			efs.resources_reload.disconnect(on_reload)
			return Errors.timeout(
				"The project scan did not finish within %d s." % (SCAN_TIMEOUT_MSEC / 1000.0),
				"The editor may be importing many files; call reload_project again later."
			)
		await tree.process_frame
	# Let deferred reloads the scan queued run.
	await tree.process_frame
	await tree.process_frame
	efs.resources_reload.disconnect(on_reload)

	var reloaded: Array = []
	var kept: Array = []
	var current: Node = SceneAccess.edited_root()
	var current_path: String = current.scene_file_path if current != null else ""
	for tab: Dictionary in SceneAccess.tabs():
		var path: String = tab["path"]
		if path.is_empty() or not _scenes.changed(path):
			continue
		if tab["unsaved"]:
			kept.append(path)
			continue
		EditorInterface.reload_scene_from_path(path)
		await tree.process_frame
		_scenes.record(path)
		reloaded.append(path)
	if not current_path.is_empty() and SceneAccess.edited_root() != null and SceneAccess.edited_root().scene_file_path != current_path:
		await SceneAccess.open(current_path, _log_buffer)

	if ScriptTabs.has_tab_api():
		for path: String in ScriptTabs.open_paths():
			if path.contains("::") or not FileAccess.file_exists(path):
				continue
			var disk: String = FileAccess.get_file_as_string(path)
			var buffer: Variant = ScriptTabs.buffer_text(path)
			if not buffer is String or str(buffer).replace("\r", "") == disk.replace("\r", ""):
				continue
			if ScriptTabs.is_unsaved(path) == true:
				kept.append(path)
				continue
			var diagnosis: Dictionary = await _diagnostics.diagnose(path, disk)
			await ScriptFiles.after_write(path, disk, GdDiagnostics.compiles(diagnosis))
			if ScriptTabs.reopen(path) == OK:
				reloaded.append(path)
	for path: String in reloaded_resources:
		if not reloaded.has(path) and not kept.has(path):
			reloaded.append(path)
	var result: Dictionary = {
		"rescanned": true,
		"duration_ms": Time.get_ticks_msec() - started,
		"reloaded": reloaded,
		"kept_unsaved": kept,
	}
	if not ScriptTabs.has_tab_api():
		result["note"] = "Open script tabs are reloaded only on Godot %s or newer; on this version they keep their text." % ScriptTabs.MIN_TAB_API
	var dialogs: Array = EditorUi.close_new_dialogs(dialogs_before)
	if not dialogs.is_empty():
		result["dialogs"] = dialogs
	return result


func _restart(save: bool, discard: bool) -> Variant:
	if save and discard:
		return Errors.invalid_params("Pass save or discard_unsaved, not both.")
	if EditorInterface.is_playing_scene():
		return Errors.editor_busy("A game started from the editor is running; the editor would ask before restarting.", "Stop it with stop_scene first.")
	var state: Dictionary = await _editor_commands.get_unsaved_state({})
	var unsaved_scenes: Array = []
	var new_scenes: Array = []
	for scene: Dictionary in state["scenes"]:
		if scene["unsaved"]:
			if scene["path"] == null:
				new_scenes.append(scene["root"])
			else:
				unsaved_scenes.append(scene["path"])
	var unsaved_scripts: Array = []
	var scripts: Variant = state.get("scripts")
	if scripts is Array:
		var list: Array = scripts
		for script: Dictionary in list:
			if script["unsaved"]:
				unsaved_scripts.append(script["path"])
	var anything: bool = not (unsaved_scenes.is_empty() and new_scenes.is_empty() and unsaved_scripts.is_empty())
	if anything and not save and not discard:
		return Errors.editor_busy(
			"There are unsaved changes; restarting would lose them or stop at a save dialog.",
			"Pass save: true to save them first (save_all), or discard_unsaved: true to drop them.",
			{"scenes": unsaved_scenes, "new_scenes": new_scenes, "scripts": unsaved_scripts}
		)
	if save and not new_scenes.is_empty():
		return Errors.editor_busy(
			"Scenes that were never saved have changes: %s. They have no path to save to." % ", ".join(PackedStringArray(new_scenes)),
			"Save them with save_scene and save_as first, or pass discard_unsaved: true.",
			{"new_scenes": new_scenes}
		)
	if save and anything:
		var saved: Dictionary = await _editor_commands.save_all({})
		var skipped: Array = saved["skipped"]
		if not skipped.is_empty():
			return Errors.editor_busy("Some changes could not be saved, so the editor was not restarted.", "", {"skipped": skipped})
	if discard and anything:
		await _discard_all(unsaved_scripts)
	if Engine.has_meta(RESTART_RESULT_META):
		Engine.remove_meta(RESTART_RESULT_META)
	_dialogs_before_restart = EditorUi.visible_dialogs()
	var restarter: Node = _make_helper(RESTARTER_SOURCE, "GodotMcpMaxRestarter")
	if restarter == null:
		return Errors.internal("The editor restarter could not be compiled.")
	restarter.set("real_arguments", LaunchArgs.arguments())
	restarter.set("headless", DisplayServer.get_name() == "headless")
	restarter.set("patcher", get_script())
	# The restarter runs on a later frame, after this answer is sent: the
	# editor frees this plugin while it restarts.
	EditorInterface.get_base_control().add_child.call_deferred(restarter)
	return {"restarting": true, "old_pid": OS.get_process_id()}


## {"restarting": true} once the editor has accepted a restart started by
## reload_project, {"restarting": false, "dialogs"} when it asked a
## question instead (the dialogs are closed), or {"restarting": null} while
## the restart has not been tried yet.
func restart_status(_params: Dictionary) -> Variant:
	if not Engine.has_meta(RESTART_RESULT_META):
		return {"restarting": null}
	var value: Variant = Engine.get_meta(RESTART_RESULT_META)
	if value is Dictionary:
		var result: Dictionary = value
		if result.get("restarting") == false and not result.has("dialogs"):
			result["dialogs"] = EditorUi.close_new_dialogs(_dialogs_before_restart)
			Engine.set_meta(RESTART_RESULT_META, result)
		return result.duplicate(true)
	return {"restarting": null}


## Closes every scene with unsaved changes and every unsaved script tab
## without saving.
func _discard_all(unsaved_scripts: Array) -> void:
	for path: Variant in unsaved_scripts:
		ScriptTabs.close(str(path))
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	for i: int in 64:
		var target: Node = null
		for tab: Dictionary in SceneAccess.tabs():
			if tab["unsaved"]:
				target = tab["root"]
				break
		if target == null:
			return
		var index: int = SceneAccess.tabs().map(func(t: Dictionary) -> Node: return t["root"]).find(target)
		if SceneAccess.edited_root() != target:
			if not target.scene_file_path.is_empty():
				await SceneAccess.open(target.scene_file_path, _log_buffer)
			else:
				EditorUi.select_scene_tab(index)
				await tree.process_frame
		if SceneAccess.edited_root() != target:
			return
		await SceneAccess.close_current()
		await tree.process_frame


## The arguments for the restarted editor: the editor's own list plus the
## KEEP_ON_RESTART arguments of the real command line that it left out.
## headless adds --headless when the display server is headless but the
## command line did not say so (--display-driver headless is kept by the
## editor itself).
static func restart_arguments(own: PackedStringArray, real: PackedStringArray, headless: bool) -> PackedStringArray:
	var out: PackedStringArray = own.duplicate()
	var extra: PackedStringArray = PackedStringArray()
	for flag: String in KEEP_ON_RESTART:
		if out.has(flag):
			continue
		var count: int = KEEP_ON_RESTART[flag]
		for i: int in real.size():
			var arg: String = real[i]
			if arg == flag and i + count < real.size():
				extra.append(flag)
				for j: int in count:
					extra.append(real[i + 1 + j])
				break
			if count > 0 and arg.begins_with(flag + "="):
				extra.append(arg)
				break
	if headless and not out.has("--headless") and not extra.has("--headless") and not out.has("--display-driver"):
		extra.append("--headless")
	extra.append_array(out)
	return extra


# --- reload_plugin ---------------------------------------------------------------


## Returns {"reloading": true, "plugin_version", "pid"} and reloads the
## plugin right after the answer has been sent.
func reload_plugin(_params: Dictionary) -> Variant:
	var name: String = Paths.PLUGIN_DIR.get_file()
	if not EditorInterface.is_plugin_enabled(name):
		return Errors.internal("The plugin %s is not registered as enabled, so it cannot reload itself." % name)
	# Enabling the plugin parses plugin.gd and its preloads from disk, so a
	# script that does not compile would leave the editor without the
	# plugin. Check every changed script first.
	var broken: Array = []
	for path: String in plugin_scripts(Paths.PLUGIN_DIR):
		var text: String = FileAccess.get_file_as_string(path)
		if ResourceLoader.has_cached(path):
			var cached: GDScript = ResourceLoader.load(path) as GDScript
			if cached != null and cached.source_code == text:
				continue
		var diagnosis: Dictionary = await _diagnostics.diagnose(path, text)
		if not GdDiagnostics.compiles(diagnosis):
			broken.append({"path": path, "errors": diagnosis.get("errors", [])})
	if not broken.is_empty():
		return Errors.invalid_params(
			"The plugin was not reloaded: %d of its scripts do not compile." % broken.size(),
			"Fix the errors listed in data and call reload_plugin again; the running plugin is unchanged.",
			{"scripts": broken}
		)
	var reloader: Node = make_reloader()
	if reloader == null:
		return Errors.internal("The plugin reloader could not be compiled.")
	if Engine.has_meta(RELOAD_RESULT_META):
		Engine.remove_meta(RELOAD_RESULT_META)
	reloader.set("plugin_name", name)
	reloader.set("plugin_dir", Paths.PLUGIN_DIR)
	# The reloader starts on the next frame, after this answer is sent.
	EditorInterface.get_base_control().add_child.call_deferred(reloader)
	return {"reloading": true, "plugin_version": _plugin_version, "pid": OS.get_process_id()}


## Every .gd file under dir, recursively, skipping hidden folders.
static func plugin_scripts(dir: String) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	for name: String in DirAccess.get_files_at(dir):
		if name.get_extension() == "gd":
			out.append(dir.path_join(name))
	for sub: String in DirAccess.get_directories_at(dir):
		if not sub.begins_with("."):
			out.append_array(plugin_scripts(dir.path_join(sub)))
	return out


## What the last reload_plugin did, once the new plugin instance answers:
## {"reloaded": bool, "failed": [{"path"}], "recompiled": [paths]}, or
## {"reloaded": null} when no reload has finished in this editor session.
## When a changed script does not compile, the reloader puts the old code
## back so the plugin keeps working, and lists the script under failed.
func reload_plugin_result(_params: Dictionary) -> Variant:
	if not Engine.has_meta(RELOAD_RESULT_META):
		return {"reloaded": null}
	var value: Variant = Engine.get_meta(RELOAD_RESULT_META)
	if value is Dictionary:
		var result: Dictionary = value
		return result.duplicate(true)
	return {"reloaded": null}


## The reloader is compiled from RELOADER_SOURCE and never saved: it must not
## be one of the plugin's files, because it reloads them. As a node under the
## editor's base control it outlives the plugin instance it disables.
## Enabling a plugin loads its plugin.gd fresh from disk, but the scripts
## plugin.gd preloads stay cached with their old code (verified on Godot
## 4.7.2), so between disabling and enabling it gives every cached script of
## the plugin folder whose file changed the new source and recompiles it,
## dependencies first.
static func make_reloader() -> Node:
	return _make_helper(RELOADER_SOURCE, "GodotMcpMaxPluginReloader")


static func _make_helper(source: String, node_name: String) -> Node:
	var script: GDScript = GDScript.new()
	script.source_code = source
	if script.reload() != OK:
		return null
	var node: Variant = script.new()
	if node is Node:
		var helper: Node = node
		helper.name = node_name
		return helper
	return null


const RELOAD_RESULT_META: StringName = &"godot_mcp_max_reload_result"
const RESTART_RESULT_META: StringName = &"godot_mcp_max_restart_result"

## Restarts the editor from outside the plugin: restart_editor() unloads
## every addon (memdelete) before it returns, so it must not run inside a
## plugin call. Right after the call the restart arguments are known and
## get --headless and --lsp-port back (see restart_arguments()). When the
## editor asked a question instead, the result says so for restart_status.
const RESTARTER_SOURCE: String = """@tool
extends Node

var real_arguments: PackedStringArray = PackedStringArray()
var headless: bool = false
## The script with restart_arguments(); held so it outlives the plugin.
var patcher: Script = null


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	EditorInterface.restart_editor(false)
	if OS.is_restart_on_exit_set():
		var own: PackedStringArray = PackedStringArray(OS.get_restart_on_exit_arguments())
		var patched: Variant = patcher.call("restart_arguments", own, real_arguments, headless)
		OS.set_restart_on_exit(true, patched)
		Engine.set_meta(&"godot_mcp_max_restart_result", {"restarting": true})
	else:
		Engine.set_meta(&"godot_mcp_max_restart_result", {"restarting": false})
	queue_free()
"""
const RELOADER_SOURCE: String = """@tool
extends Node

var plugin_name: String = ""
var plugin_dir: String = ""


func _ready() -> void:
	_run.call_deferred()


func _run() -> void:
	# Tells the plugin's _disable_plugin() to keep the game bridge autoload.
	Engine.set_meta(&"godot_mcp_max_reloading", true)
	EditorInterface.set_plugin_enabled(plugin_name, false)
	await get_tree().process_frame
	var changed: Array[GDScript] = []
	var old_sources: PackedStringArray = PackedStringArray()
	for path: String in _ordered_scripts():
		if not ResourceLoader.has_cached(path):
			continue
		var cached: GDScript = ResourceLoader.load(path) as GDScript
		var text: String = FileAccess.get_file_as_string(path)
		if cached != null and cached.source_code != text:
			old_sources.append(cached.source_code)
			cached.source_code = text
			changed.append(cached)
	var failed: Array = []
	for script: GDScript in changed:
		if script.reload(true) != OK:
			failed.append({"path": script.resource_path})
	var recompiled: Array = []
	if failed.is_empty():
		for script: GDScript in changed:
			recompiled.append(script.resource_path)
	else:
		# Put the old code back so the plugin comes back as it was.
		for i: int in changed.size():
			changed[i].source_code = old_sources[i]
		for script: GDScript in changed:
			script.reload(true)
	EditorInterface.set_plugin_enabled(plugin_name, true)
	Engine.remove_meta(&"godot_mcp_max_reloading")
	Engine.set_meta(&"godot_mcp_max_reload_result", {"reloaded": failed.is_empty(), "failed": failed, "recompiled": recompiled})
	queue_free()


## The plugin's scripts, each after the scripts it preloads.
func _ordered_scripts() -> PackedStringArray:
	var all: PackedStringArray = PackedStringArray()
	_collect(plugin_dir, all)
	var out: PackedStringArray = PackedStringArray()
	var visiting: Dictionary = {}
	for path: String in all:
		_visit(path, all, visiting, out)
	return out


func _collect(dir: String, out: PackedStringArray) -> void:
	for name: String in DirAccess.get_files_at(dir):
		if name.get_extension() == "gd":
			out.append(dir.path_join(name))
	for sub: String in DirAccess.get_directories_at(dir):
		if not sub.begins_with("."):
			_collect(dir.path_join(sub), out)


func _visit(path: String, all: PackedStringArray, visiting: Dictionary, out: PackedStringArray) -> void:
	if visiting.has(path):
		return
	visiting[path] = true
	for dep: String in ResourceLoader.get_dependencies(path):
		var dep_path: String = dep.get_slice("::", dep.get_slice_count("::") - 1)
		if all.has(dep_path):
			_visit(dep_path, all, visiting, out)
	out.append(path)
"""
