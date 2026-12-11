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

const PLUGIN_VERSION: String = "0.1.0"
const PORT_SETTING: String = "godot_mcp_max/port"
const TEST_ENV: String = "GODOT_MCP_MAX_TEST"
const LOG_PREFIX: String = "[godot-mcp-max]"

var _log_buffer: LogBuffer = null
var _router: CommandRouter = null
var _server: WsServer = null
var _endpoint: EndpointFile = null
var _game_session: GameSession = null
## Command objects stay referenced for as long as their Callables are routed.
var _command_sets: Array[RefCounted] = []
var _active: bool = false


func _enter_tree() -> void:
	if not _should_run():
		return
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

	var token: String = Crypto.new().generate_random_bytes(32).hex_encode()
	var project_path: String = ProjectCommands.project_path()
	var godot_version: String = ProjectCommands.godot_version_string()

	_server = WsServer.new()
	_server.name = "GodotMcpMaxServer"
	_server.router = _router
	_server.token = token
	_server.hello_info = {
		"plugin_version": PLUGIN_VERSION,
		"godot_version": godot_version,
		"project_path": project_path,
		"headless": DisplayServer.get_name() == "headless",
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
		"plugin_version": PLUGIN_VERSION,
		"protocol": WsServer.PROTOCOL,
	})
	if err != OK:
		_teardown()
		return
	_active = true
	print("%s Listening on %s:%d (plugin %s)." % [LOG_PREFIX, WsServer.BIND_ADDRESS, _server.port, PLUGIN_VERSION])


func _exit_tree() -> void:
	if _active:
		print("%s Stopping." % LOG_PREFIX)
	_teardown()


func _teardown() -> void:
	_active = false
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
	for arg: String in _launch_arguments():
		if _is_tool_run_argument(arg):
			return false
	return true


static func _is_tool_run_argument(arg: String) -> bool:
	return arg == "--import" or arg.begins_with("--export-")


## The editor's launch arguments. OS.get_cmdline_args() drops the engine
## options it consumed (in Godot 4.7, `--import` is reported as just
## `--editor`), so the real command line is read from the operating system.
static func _launch_arguments() -> PackedStringArray:
	var args: PackedStringArray = OS.get_cmdline_args()
	var pid: int = OS.get_process_id()
	match OS.get_name():
		"Linux", "FreeBSD", "NetBSD", "OpenBSD", "BSD":
			var raw: PackedByteArray = FileAccess.get_file_as_bytes("/proc/%d/cmdline" % pid)
			if not raw.is_empty():
				for part: String in raw.get_string_from_utf8().split(String.chr(0), false):
					args.append(part)
			else:
				args.append_array(_run_for_words("ps", ["-o", "args=", "-p", str(pid)]))
		"macOS":
			args.append_array(_run_for_words("ps", ["-o", "command=", "-p", str(pid)]))
		"Windows":
			args.append_array(_run_for_words("powershell.exe", [
				"-NoProfile", "-NonInteractive", "-Command",
				"(Get-CimInstance Win32_Process -Filter 'ProcessId=%d').CommandLine" % pid,
			]))
	return args


static func _run_for_words(command: String, arguments: PackedStringArray) -> PackedStringArray:
	var output: Array = []
	if OS.execute(command, arguments, output, true) != 0 or output.is_empty():
		return PackedStringArray()
	return str(output[0]).strip_edges().split(" ", false)
