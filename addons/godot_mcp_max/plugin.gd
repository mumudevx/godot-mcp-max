@tool
extends EditorPlugin
## Entry point of the godot-mcp-max editor plugin.
##
## Starts the log buffer, the command router, the local WebSocket server and
## the endpoint file when the editor opens, and tears them down when the
## editor closes or the plugin is disabled.

const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const WsServer := preload("res://addons/godot_mcp_max/transport/ws_server.gd")
const EndpointFile := preload("res://addons/godot_mcp_max/transport/endpoint_file.gd")
const ProjectCommands := preload("res://addons/godot_mcp_max/commands/project_commands.gd")
const FilesystemCommands := preload("res://addons/godot_mcp_max/commands/filesystem_commands.gd")
const ProjectWriteCommands := preload("res://addons/godot_mcp_max/commands/project_write_commands.gd")
const InternalCommands := preload("res://addons/godot_mcp_max/commands/internal_commands.gd")
const InternalProjectCommands := preload("res://addons/godot_mcp_max/commands/internal_project_commands.gd")
const SceneReadCommands := preload("res://addons/godot_mcp_max/commands/scene_read_commands.gd")
const SceneCommands := preload("res://addons/godot_mcp_max/commands/scene_commands.gd")
const SceneRunCommands := preload("res://addons/godot_mcp_max/commands/scene_run_commands.gd")
const InternalSceneCommands := preload("res://addons/godot_mcp_max/commands/internal_scene_commands.gd")
const NodeCommands := preload("res://addons/godot_mcp_max/commands/node_commands.gd")
const NodePropertyCommands := preload("res://addons/godot_mcp_max/commands/node_property_commands.gd")
const NodeLinkCommands := preload("res://addons/godot_mcp_max/commands/node_link_commands.gd")
const SelectionCommands := preload("res://addons/godot_mcp_max/commands/selection_commands.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const LaunchArgs := preload("res://addons/godot_mcp_max/core/launch_args.gd")
const GdDiagnostics := preload("res://addons/godot_mcp_max/core/gd_diagnostics.gd")
const ClassDocs := preload("res://addons/godot_mcp_max/core/class_docs.gd")
const GameLog := preload("res://addons/godot_mcp_max/core/game_log.gd")
const ScriptCommands := preload("res://addons/godot_mcp_max/commands/script_commands.gd")
const ScriptCheckCommands := preload("res://addons/godot_mcp_max/commands/script_check_commands.gd")
const ScriptEditorCommands := preload("res://addons/godot_mcp_max/commands/script_editor_commands.gd")
const LogCommands := preload("res://addons/godot_mcp_max/commands/log_commands.gd")
const InternalScriptCommands := preload("res://addons/godot_mcp_max/commands/internal_script_commands.gd")
const EditorScriptCommands := preload("res://addons/godot_mcp_max/commands/editor_script_commands.gd")
const EditorCommands := preload("res://addons/godot_mcp_max/commands/editor_commands.gd")
const EditorReloadCommands := preload("res://addons/godot_mcp_max/commands/editor_reload_commands.gd")
const ScreenshotCommands := preload("res://addons/godot_mcp_max/commands/screenshot_commands.gd")
const InternalEditorCommands := preload("res://addons/godot_mcp_max/commands/internal_editor_commands.gd")
const DialogWatcher := preload("res://addons/godot_mcp_max/core/dialog_watcher.gd")
const SceneDiskState := preload("res://addons/godot_mcp_max/core/scene_disk_state.gd")
const RuntimeCommands := preload("res://addons/godot_mcp_max/commands/runtime_commands.gd")
const InternalRuntimeCommands := preload("res://addons/godot_mcp_max/commands/internal_runtime_commands.gd")
const ResourceCommands := preload("res://addons/godot_mcp_max/commands/resource_commands.gd")
const ShaderCommands := preload("res://addons/godot_mcp_max/commands/shader_commands.gd")
const ShaderMaterialCommands := preload("res://addons/godot_mcp_max/commands/shader_material_commands.gd")
const VisualSceneCommands := preload("res://addons/godot_mcp_max/commands/visual_scene_commands.gd")
const LightingCommands := preload("res://addons/godot_mcp_max/commands/lighting_commands.gd")
const GridmapCommands := preload("res://addons/godot_mcp_max/commands/gridmap_commands.gd")
const ParticleCommands := preload("res://addons/godot_mcp_max/commands/particle_commands.gd")
const InputCommands := preload("res://addons/godot_mcp_max/commands/input_commands.gd")
const TestingCommands := preload("res://addons/godot_mcp_max/commands/testing_commands.gd")
const OneShotGuard := preload("res://addons/godot_mcp_max/core/one_shot_guard.gd")
const AnimationCommands := preload("res://addons/godot_mcp_max/commands/animation_commands.gd")
const AnimationTreeCommands := preload("res://addons/godot_mcp_max/commands/animation_tree_commands.gd")
const IkCommands := preload("res://addons/godot_mcp_max/commands/ik_commands.gd")
const PhysicsCommands := preload("res://addons/godot_mcp_max/commands/physics_commands.gd")
const NavigationCommands := preload("res://addons/godot_mcp_max/commands/navigation_commands.gd")
const AudioCommands := preload("res://addons/godot_mcp_max/commands/audio_commands.gd")
const TilemapCommands := preload("res://addons/godot_mcp_max/commands/tilemap_commands.gd")
const ThemeCommands := preload("res://addons/godot_mcp_max/commands/theme_commands.gd")
const ControlCommands := preload("res://addons/godot_mcp_max/commands/control_commands.gd")
const BatchCommands := preload("res://addons/godot_mcp_max/commands/batch_commands.gd")
const AnalysisCommands := preload("res://addons/godot_mcp_max/commands/analysis_commands.gd")
const LookdevCommands := preload("res://addons/godot_mcp_max/commands/lookdev_commands.gd")
const LookdevCaptureCommands := preload("res://addons/godot_mcp_max/commands/lookdev_capture_commands.gd")
const VfxCommands := preload("res://addons/godot_mcp_max/commands/vfx_commands.gd")
const VfxRecipeCommands := preload("res://addons/godot_mcp_max/commands/vfx_recipe_commands.gd")
const ProjectIndex := preload("res://addons/godot_mcp_max/core/project_index.gd")

## The plugin's version is the one in plugin.cfg, which must match the
## server package's version (a server test checks both files).
const PLUGIN_CFG: String = "res://addons/godot_mcp_max/plugin.cfg"
const PORT_SETTING: String = "godot_mcp_max/port"
const TEST_ENV: String = "GODOT_MCP_MAX_TEST"
const LOG_PREFIX: String = "[godot-mcp-max]"
## The game bridge autoload (runtime/game_bridge.gd): registered when the
## plugin is enabled, removed when it is disabled.
const BRIDGE_AUTOLOAD: String = "GodotMcpMaxBridge"
const BRIDGE_SCRIPT: String = "res://addons/godot_mcp_max/runtime/game_bridge.gd"
## Set by reload_plugin's reloader while it disables and enables the plugin.
const RELOADING_META: StringName = &"godot_mcp_max_reloading"
const BRIDGE_SETTING: String = "autoload/" + BRIDGE_AUTOLOAD
## How often the running game's log file is read while a game runs.
const GAME_LOG_POLL_SECONDS: float = 0.25

var _log_buffer: LogBuffer = null
var _router: CommandRouter = null
var _server: WsServer = null
var _endpoint: EndpointFile = null
var _game_session: GameSession = null
var _diagnostics: GdDiagnostics = null
var _game_log: GameLog = null
var _game_log_timer: Timer = null
var _dialog_watcher: DialogWatcher = null
var _scene_disk_state: SceneDiskState = null
var _one_shot_guard: OneShotGuard = null
## Command objects stay referenced for as long as their Callables are routed.
var _command_sets: Array[RefCounted] = []
var _active: bool = false
var _version: String = ""


## The version field of plugin.cfg ("" when it cannot be read).
static func read_plugin_version() -> String:
	var cfg: ConfigFile = ConfigFile.new()
	if cfg.load(PLUGIN_CFG) != OK:
		return ""
	return str(cfg.get_value("plugin", "version", ""))


func _enter_tree() -> void:
	if not _should_run():
		return
	_version = read_plugin_version()
	_log_buffer = LogBuffer.new()
	OS.add_logger(_log_buffer)

	_router = CommandRouter.new()
	var project_commands: ProjectCommands = ProjectCommands.new()
	project_commands.register(_router)
	_command_sets.append(project_commands)
	var project_write_commands: ProjectWriteCommands = ProjectWriteCommands.new()
	project_write_commands.register(_router)
	_command_sets.append(project_write_commands)
	var filesystem_commands: FilesystemCommands = FilesystemCommands.new()
	filesystem_commands.register(_router)
	_command_sets.append(filesystem_commands)
	_game_session = GameSession.new()
	add_debugger_plugin(_game_session)
	var scene_read_commands: SceneReadCommands = SceneReadCommands.new(_log_buffer)
	scene_read_commands.register(_router)
	_command_sets.append(scene_read_commands)
	var scene_commands: SceneCommands = SceneCommands.new(_log_buffer)
	scene_commands.register(_router)
	_command_sets.append(scene_commands)
	var scene_run_commands: SceneRunCommands = SceneRunCommands.new(_log_buffer, _game_session)
	scene_run_commands.register(_router)
	_command_sets.append(scene_run_commands)
	var node_commands: NodeCommands = NodeCommands.new(_log_buffer)
	node_commands.register(_router)
	_command_sets.append(node_commands)
	var node_property_commands: NodePropertyCommands = NodePropertyCommands.new(_log_buffer)
	node_property_commands.register(_router)
	_command_sets.append(node_property_commands)
	var node_link_commands: NodeLinkCommands = NodeLinkCommands.new(_log_buffer)
	node_link_commands.register(_router)
	_command_sets.append(node_link_commands)
	var selection_commands: SelectionCommands = SelectionCommands.new(_log_buffer)
	selection_commands.register(_router)
	_command_sets.append(selection_commands)
	_diagnostics = GdDiagnostics.new(_log_buffer)
	var class_docs: ClassDocs = ClassDocs.new()
	var script_commands: ScriptCommands = ScriptCommands.new(_diagnostics)
	script_commands.register(_router)
	_command_sets.append(script_commands)
	var script_check_commands: ScriptCheckCommands = ScriptCheckCommands.new(_diagnostics, class_docs)
	script_check_commands.register(_router)
	_command_sets.append(script_check_commands)
	var script_editor_commands: ScriptEditorCommands = ScriptEditorCommands.new(_log_buffer, _diagnostics)
	script_editor_commands.register(_router)
	_command_sets.append(script_editor_commands)
	_game_log = GameLog.new(_log_buffer, _game_session)
	var log_commands: LogCommands = LogCommands.new(_log_buffer, _game_log)
	log_commands.register(_router)
	_command_sets.append(log_commands)
	var editor_script_commands: EditorScriptCommands = EditorScriptCommands.new(_log_buffer, _diagnostics)
	editor_script_commands.register(_router)
	_command_sets.append(editor_script_commands)
	_dialog_watcher = DialogWatcher.new()
	_dialog_watcher.name = "GodotMcpMaxDialogWatcher"
	add_child(_dialog_watcher)
	var editor_commands: EditorCommands = EditorCommands.new(_log_buffer, _dialog_watcher)
	editor_commands.register(_router)
	_command_sets.append(editor_commands)
	_scene_disk_state = SceneDiskState.new()
	_scene_disk_state.observe()
	scene_changed.connect(_on_scene_changed)
	scene_saved.connect(_on_scene_saved)
	var editor_reload_commands: EditorReloadCommands = EditorReloadCommands.new(_log_buffer, _diagnostics, _scene_disk_state, editor_commands, _version)
	editor_reload_commands.register(_router)
	_command_sets.append(editor_reload_commands)
	var screenshot_commands: ScreenshotCommands = ScreenshotCommands.new()
	screenshot_commands.register(_router)
	_command_sets.append(screenshot_commands)
	var runtime_commands: RuntimeCommands = RuntimeCommands.new(_game_session, _diagnostics)
	runtime_commands.register(_router)
	_command_sets.append(runtime_commands)
	var resource_commands: ResourceCommands = ResourceCommands.new(_log_buffer)
	resource_commands.register(_router)
	_command_sets.append(resource_commands)
	var shader_commands: ShaderCommands = ShaderCommands.new(_log_buffer)
	shader_commands.register(_router)
	_command_sets.append(shader_commands)
	var shader_material_commands: ShaderMaterialCommands = ShaderMaterialCommands.new(_log_buffer, _game_session)
	shader_material_commands.register(_router)
	_command_sets.append(shader_material_commands)
	var visual_scene_commands: VisualSceneCommands = VisualSceneCommands.new(_log_buffer, editor_commands)
	visual_scene_commands.register(_router)
	_command_sets.append(visual_scene_commands)
	var lighting_commands: LightingCommands = LightingCommands.new(_log_buffer)
	lighting_commands.register(_router)
	_command_sets.append(lighting_commands)
	var gridmap_commands: GridmapCommands = GridmapCommands.new(_log_buffer)
	gridmap_commands.register(_router)
	_command_sets.append(gridmap_commands)
	var particle_commands: ParticleCommands = ParticleCommands.new(_log_buffer)
	particle_commands.register(_router)
	_command_sets.append(particle_commands)
	var input_commands: InputCommands = InputCommands.new(_game_session)
	input_commands.register(_router)
	_command_sets.append(input_commands)
	var testing_commands: TestingCommands = TestingCommands.new(_game_session, scene_run_commands)
	testing_commands.register(_router)
	_command_sets.append(testing_commands)
	var animation_commands: AnimationCommands = AnimationCommands.new(_log_buffer)
	animation_commands.register(_router)
	_command_sets.append(animation_commands)
	var animation_tree_commands: AnimationTreeCommands = AnimationTreeCommands.new(_log_buffer, _game_session)
	animation_tree_commands.register(_router)
	_command_sets.append(animation_tree_commands)
	var ik_commands: IkCommands = IkCommands.new(_log_buffer)
	ik_commands.register(_router)
	_command_sets.append(ik_commands)
	var physics_commands: PhysicsCommands = PhysicsCommands.new(_log_buffer, _game_session)
	physics_commands.register(_router)
	_command_sets.append(physics_commands)
	var navigation_commands: NavigationCommands = NavigationCommands.new(_log_buffer, _game_session)
	navigation_commands.register(_router)
	_command_sets.append(navigation_commands)
	var audio_commands: AudioCommands = AudioCommands.new(_log_buffer, _game_session)
	audio_commands.register(_router)
	_command_sets.append(audio_commands)
	var tilemap_commands: TilemapCommands = TilemapCommands.new(_log_buffer)
	tilemap_commands.register(_router)
	_command_sets.append(tilemap_commands)
	var theme_commands: ThemeCommands = ThemeCommands.new(_log_buffer)
	theme_commands.register(_router)
	_command_sets.append(theme_commands)
	var control_commands: ControlCommands = ControlCommands.new(_log_buffer)
	control_commands.register(_router)
	_command_sets.append(control_commands)
	var project_index: ProjectIndex = ProjectIndex.new()
	var batch_commands: BatchCommands = BatchCommands.new(_log_buffer, project_index)
	batch_commands.register(_router)
	_command_sets.append(batch_commands)
	var analysis_commands: AnalysisCommands = AnalysisCommands.new(project_index, batch_commands)
	analysis_commands.register(_router)
	_command_sets.append(analysis_commands)
	var lookdev_commands: LookdevCommands = LookdevCommands.new(_log_buffer)
	lookdev_commands.register(_router)
	_command_sets.append(lookdev_commands)
	var lookdev_capture_commands: LookdevCaptureCommands = LookdevCaptureCommands.new(_log_buffer, _game_session)
	lookdev_capture_commands.register(_router)
	_command_sets.append(lookdev_capture_commands)
	var vfx_commands: VfxCommands = VfxCommands.new(_log_buffer)
	vfx_commands.register(_router)
	_command_sets.append(vfx_commands)
	var vfx_recipe_commands: VfxRecipeCommands = VfxRecipeCommands.new(_log_buffer, vfx_commands)
	vfx_recipe_commands.register(_router)
	_command_sets.append(vfx_recipe_commands)
	_one_shot_guard = OneShotGuard.new()
	_one_shot_guard.start()
	_game_log_timer = Timer.new()
	_game_log_timer.name = "GodotMcpMaxGameLog"
	_game_log_timer.wait_time = GAME_LOG_POLL_SECONDS
	_game_log_timer.timeout.connect(_poll_game_log)
	add_child(_game_log_timer)
	_game_log_timer.start()
	if OS.get_environment(TEST_ENV) == "1":
		var internal_commands: InternalCommands = InternalCommands.new(_log_buffer)
		internal_commands.register(_router)
		_command_sets.append(internal_commands)
		var internal_project_commands: InternalProjectCommands = InternalProjectCommands.new()
		internal_project_commands.register(_router)
		_command_sets.append(internal_project_commands)
		var internal_scene_commands: InternalSceneCommands = InternalSceneCommands.new(_log_buffer, _game_session)
		internal_scene_commands.register(_router)
		_command_sets.append(internal_scene_commands)
		var internal_script_commands: InternalScriptCommands = InternalScriptCommands.new(_diagnostics)
		internal_script_commands.register(_router)
		_command_sets.append(internal_script_commands)
		var internal_editor_commands: InternalEditorCommands = InternalEditorCommands.new()
		internal_editor_commands.register(_router)
		_command_sets.append(internal_editor_commands)
		var internal_runtime_commands: InternalRuntimeCommands = InternalRuntimeCommands.new(_game_session, _one_shot_guard)
		internal_runtime_commands.register(_router)
		_command_sets.append(internal_runtime_commands)
		# The cache of the batch and analysis tools: its counters, and with
		# clear: true it is emptied (timing tests measure cold runs).
		_router.register("internal.project_index", func(params: Dictionary) -> Variant:
			var counts: Dictionary = {"hits": project_index.hits, "misses": project_index.misses}
			if params.get("clear") == true:
				project_index.clear()
			return counts)

	var token: String = Crypto.new().generate_random_bytes(32).hex_encode()
	var project_path: String = ProjectCommands.project_path()
	var godot_version: String = ProjectCommands.godot_version_string()

	_server = WsServer.new()
	_server.name = "GodotMcpMaxServer"
	_server.router = _router
	_server.token = token
	_server.client_closed.connect(_on_client_closed)
	_server.hello_info = {
		"plugin_version": _version,
		"godot_version": godot_version,
		"project_path": project_path,
		"headless": DisplayServer.get_name() == "headless",
		"executable": OS.get_executable_path(),
	}
	add_child(_server)
	var port_setting: Variant = ProjectSettings.get_setting(PORT_SETTING, 0)
	var requested_port: int = 0
	if port_setting is int:
		requested_port = port_setting
	elif port_setting != null:
		push_error("%s %s must be an integer; using automatic port selection." % [LOG_PREFIX, PORT_SETTING])
	if _server.start(requested_port) != OK:
		_teardown()
		return

	_endpoint = EndpointFile.new()
	var err: Error = _endpoint.write({
		"port": _server.port,
		"pid": OS.get_process_id(),
		"token": token,
		"project_path": project_path,
		"godot_version": godot_version,
		"plugin_version": _version,
		"protocol": WsServer.PROTOCOL,
		"executable": OS.get_executable_path(),
	})
	if err != OK:
		_teardown()
		return
	_active = true
	print("%s Listening on %s:%d (plugin %s)." % [LOG_PREFIX, WsServer.BIND_ADDRESS, _server.port, _version])


## Called when the plugin is enabled (Project Settings > Plugins,
## EditorInterface.set_plugin_enabled), not on every editor start. Godot
## 4.7.2 stores the autoload as a uid:// path and does not save
## project.godot by itself, so the plugin saves it.
func _enable_plugin() -> void:
	if _bridge_registered():
		return
	if Engine.has_meta(RELOADING_META):
		# A project whose plugin was enabled before the bridge existed gets it
		# on reload_plugin. add_autoload_singleton() would put an "Add
		# Autoload" step on the global undo history, and the next restart
		# would ask to save modified resources; the setting itself is the same.
		ProjectSettings.set_setting(BRIDGE_SETTING, "*" + BRIDGE_SCRIPT)
	else:
		add_autoload_singleton(BRIDGE_AUTOLOAD, BRIDGE_SCRIPT)
	_save_project_settings()


## Called when the plugin is disabled.
func _disable_plugin() -> void:
	# reload_plugin disables and enables the plugin; removing and adding the
	# autoload there would put two steps on the editor's global undo history
	# (the project would count as modified) for no change.
	if Engine.has_meta(RELOADING_META):
		return
	if ProjectSettings.has_setting(BRIDGE_SETTING):
		remove_autoload_singleton(BRIDGE_AUTOLOAD)
		_save_project_settings()


## Saves project.godot once the editor has finished enabling or disabling
## the plugin: it updates editor_plugins/enabled only after _enable_plugin()
## and _disable_plugin() return, and saves that later on a timer. Saving
## right away would write the old plugin list, and an editor restarted
## before the timer fires would start without the plugin (seen on 4.7.2).
## Deferred on the ProjectSettings singleton, because a disabled plugin is
## freed before the deferred call runs.
static func _save_project_settings() -> void:
	ProjectSettings.save.call_deferred()


## True when the bridge autoload is registered and points at its script
## (as a res:// or uid:// path).
static func _bridge_registered() -> bool:
	var raw: String = str(ProjectSettings.get_setting(BRIDGE_SETTING, ""))
	if not raw.begins_with("*"):
		return false
	var path: String = raw.substr(1)
	if path.begins_with("uid://"):
		var id: int = ResourceUID.text_to_id(path)
		if id == ResourceUID.INVALID_ID or not ResourceUID.has_id(id):
			return false
		path = ResourceUID.get_id_path(id)
	return path == BRIDGE_SCRIPT


func _exit_tree() -> void:
	if _active:
		print("%s Stopping." % LOG_PREFIX)
	_teardown()


func _on_scene_changed(_root: Node) -> void:
	if _scene_disk_state != null:
		_scene_disk_state.observe()
	if _one_shot_guard != null:
		_one_shot_guard.scan()


## Called by the editor before it saves scenes.
func _apply_changes() -> void:
	if _one_shot_guard != null:
		_one_shot_guard.before_save()


## Simulated input a client held is released when no client is left.
func _on_client_closed(remaining: int) -> void:
	if remaining == 0 and _game_session != null:
		_game_session.notify_all("release_inputs", {})


func _on_scene_saved(path: String) -> void:
	if _scene_disk_state != null:
		_scene_disk_state.record(path)


func _poll_game_log() -> void:
	if _game_log != null:
		_game_log.poll()


func _teardown() -> void:
	_active = false
	if _one_shot_guard != null:
		_one_shot_guard.stop()
		_one_shot_guard = null
	if _game_session != null:
		# Simulated input held in running games is released with the plugin.
		_game_session.notify_all("release_inputs", {})
	if _game_log_timer != null:
		_game_log_timer.stop()
		_game_log_timer.queue_free()
		_game_log_timer = null
	_game_log = null
	if scene_changed.is_connected(_on_scene_changed):
		scene_changed.disconnect(_on_scene_changed)
	if scene_saved.is_connected(_on_scene_saved):
		scene_saved.disconnect(_on_scene_saved)
	_scene_disk_state = null
	if _dialog_watcher != null:
		_dialog_watcher.configure(false, "cancel")
		_dialog_watcher.queue_free()
		_dialog_watcher = null
	if _diagnostics != null:
		_diagnostics.close()
		_diagnostics = null
	if _endpoint != null:
		_endpoint.remove()
		_endpoint = null
	if _server != null:
		_server.stop()
		_server.queue_free()
		_server = null
	_command_sets.clear()
	_router = null
	if _game_session != null:
		remove_debugger_plugin(_game_session)
		_game_session = null
	if _log_buffer != null:
		OS.remove_logger(_log_buffer)
		_log_buffer = null


## The plugin serves only a normal editor session: not an import or export
## run, and never inside a running game.
static func _should_run() -> bool:
	if not Engine.is_editor_hint():
		return false
	for arg: String in LaunchArgs.arguments():
		if _is_tool_run_argument(arg):
			return false
	return true


static func _is_tool_run_argument(arg: String) -> bool:
	return arg == "--import" or arg.begins_with("--export-")
