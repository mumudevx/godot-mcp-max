@tool
extends RefCounted
## Editor tools: get_signals, get_unsaved_state, save_all, show_editor_dock,
## get_editor_camera, set_editor_camera, set_auto_dismiss.
##
## Main screens use EditorInterface.set_main_screen_editor(); docks use the
## public EditorDock class of Godot 4.6+; the camera and dialog helpers are
## in core/editor_camera.gd and core/editor_ui.gd, which list the editor
## internals they rely on.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ScriptTabs := preload("res://addons/godot_mcp_max/core/script_tabs.gd")
const EditorUi := preload("res://addons/godot_mcp_max/core/editor_ui.gd")
const EditorCamera := preload("res://addons/godot_mcp_max/core/editor_camera.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const DialogWatcher := preload("res://addons/godot_mcp_max/core/dialog_watcher.gd")
const SceneCommands := preload("res://addons/godot_mcp_max/commands/scene_commands.gd")

## Main screens of a standard editor, used when the bar cannot be read.
const DEFAULT_MAIN_SCREENS: PackedStringArray = ["2D", "3D", "Script", "Game", "AssetLib"]
## Older dock names that map to a dock of the running editor. Godot 4.7
## split the Node dock into Signals and Groups.
const DOCK_ALIASES: Dictionary[String, String] = {"node": "signals"}
const MIN_DOCK_API: String = "4.6"
const MAIN_SCREEN_WAIT_FRAMES: int = 10
const VIEWPORTS: PackedStringArray = ["3d", "2d"]
const PROJECTIONS: PackedStringArray = ["perspective", "orthogonal"]
const MIN_FOV: float = 1.0
const MAX_FOV: float = 179.0
## Degrees below which a roll counts as none.
const ANGLE_EPSILON: float = 0.001
## Distance used to frame a node that has no visual bounds.
const FOCUS_MIN_RADIUS: float = 0.5
const MIN_ZOOM: float = 0.01
const MAX_ZOOM: float = 256.0

var _log_buffer: LogBuffer = null
var _watcher: DialogWatcher = null
## The pivot distance after the last set_editor_camera, with the camera
## transform it was for: reported by get_editor_camera while the view has not
## moved since.
var _known_distance: Variant = null
var _known_transform: Transform3D = Transform3D()


func _init(log_buffer: LogBuffer, watcher: DialogWatcher) -> void:
	_log_buffer = log_buffer
	_watcher = watcher


func register(router: CommandRouter) -> void:
	router.register("get_signals", get_signals)
	router.register("get_unsaved_state", get_unsaved_state)
	router.register("save_all", save_all)
	router.register("show_editor_dock", show_editor_dock)
	router.register("get_editor_camera", get_editor_camera)
	router.register("set_editor_camera", set_editor_camera)
	router.register("set_auto_dismiss", set_auto_dismiss)


# --- get_signals ---------------------------------------------------------------


## Returns {"path", "type", "script"?, "signals": [{"name", "arguments",
## "defined_in", "connections": [...]}]}.
func get_signals(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var inherited: Variant = Params.optional_bool(params, "include_inherited", true)
	if inherited is Errors.McpError:
		return inherited
	var connected_only: Variant = Params.optional_bool(params, "connected_only", false)
	if connected_only is Errors.McpError:
		return connected_only
	var filter: Variant = Params.optional_string(params, "filter", "")
	if filter is Errors.McpError:
		return filter
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var script: Script = _script_of(node)
	# A node's own signals: its script's when it has one, else its class's.
	var own: String = _script_label(script) if script != null else node.get_class()
	var needle: String = str(filter).to_lower()
	var signals: Array = []
	var editor_connections: int = 0
	for sig: Dictionary in node.get_signal_list():
		var name: String = str(sig["name"])
		if not needle.is_empty() and not name.to_lower().contains(needle):
			continue
		var defined_in: String = _defined_in(node, name)
		if inherited == false and defined_in != own:
			continue
		var connections: Array = []
		for connection: Dictionary in node.get_signal_connection_list(name):
			if _is_editor_connection(root, connection):
				editor_connections += 1
				continue
			connections.append(_connection(root, node, connection))
		if connected_only == true and connections.is_empty():
			continue
		signals.append({
			"name": name,
			"arguments": _arguments(_array(sig.get("args", []))),
			"defined_in": defined_in,
			"connections": connections,
		})
	var result: Dictionary = {"path": SceneAccess.node_path(root, node), "type": node.get_class(), "signals": signals}
	if script != null:
		result["script"] = _script_label(script)
	result["scene"] = SceneAccess.path_or_null(root)
	if editor_connections > 0:
		result["editor_connections_hidden"] = editor_connections
	var flags: Dictionary = info["flags"]
	result.merge(flags)
	return result


## True for a connection the editor itself made to watch the node (a
## non-persistent connection to an object outside the edited scene, such as
## the Scene dock). The running game never has these, so they are left out.
static func _is_editor_connection(root: Node, connection: Dictionary) -> bool:
	var flags: int = connection.get("flags", 0)
	if flags & CONNECT_PERSIST != 0:
		return false
	var callable: Callable = connection["callable"]
	var target: Object = callable.get_object()
	if target is Node:
		var target_node: Node = target
		return not (target_node == root or root.is_ancestor_of(target_node))
	return target != null and target.get_script() == null


static func _script_of(node: Node) -> Script:
	var attached: Variant = node.get_script()
	if attached is Script:
		var script: Script = attached
		return script
	return null


static func _array(value: Variant) -> Array:
	if value is Array:
		var list: Array = value
		return list
	return []


static func _script_label(script: Script) -> String:
	return script.resource_path if not script.resource_path.is_empty() else "<built-in script>"


## Where a signal of node is declared: the script (res:// path) that adds it,
## or the engine class.
static func _defined_in(node: Node, name: String) -> String:
	var script: Script = _script_of(node)
	while script != null:
		var base: Script = script.get_base_script()
		var here: bool = _script_declares(script, name)
		if here and (base == null or not _script_declares(base, name)):
			return _script_label(script)
		script = base
	var cls: String = node.get_class()
	while not cls.is_empty():
		if ClassDB.class_has_signal(cls, name) and not (ClassDB.get_parent_class(cls) != "" and ClassDB.class_has_signal(ClassDB.get_parent_class(cls), name)):
			return cls
		cls = ClassDB.get_parent_class(cls)
	return node.get_class()


static func _script_declares(script: Script, name: String) -> bool:
	for sig: Dictionary in script.get_script_signal_list():
		if str(sig["name"]) == name:
			return true
	return false


static func _arguments(args: Array) -> Array:
	var out: Array = []
	for arg: Variant in args:
		if not arg is Dictionary:
			continue
		var info: Dictionary = arg
		out.append({"name": str(info.get("name", "")), "type": _type_label(info)})
	return out


static func _type_label(info: Dictionary) -> String:
	var type: int = info.get("type", TYPE_NIL)
	if type == TYPE_NIL:
		return "Variant"
	if type == TYPE_OBJECT:
		var cls: String = str(info.get("class_name", ""))
		return cls if not cls.is_empty() else "Object"
	return type_string(type)


static func _connection(root: Node, node: Node, connection: Dictionary) -> Dictionary:
	var callable: Callable = connection["callable"]
	var flags: int = connection.get("flags", 0)
	var target: Object = callable.get_object()
	var target_text: Variant = null
	var in_scene: bool = false
	if target is Node:
		var target_node: Node = target
		if target_node == root or root.is_ancestor_of(target_node):
			target_text = SceneAccess.node_path(root, target_node)
			in_scene = SceneAccess.belongs_to_scene(root, target_node)
		elif target_node.is_inside_tree():
			target_text = str(target_node.get_path())
		else:
			target_text = {"$node": null, "class": target_node.get_class()}
	elif target != null:
		target_text = {"$object": target.get_class()}
	var persist: bool = flags & CONNECT_PERSIST != 0
	return {
		"target": target_text,
		"method": str(callable.get_method()),
		"flags": flags,
		"binds": VariantCodec.encode(callable.get_bound_arguments()),
		"unbinds": callable.get_unbound_arguments_count(),
		"saved": persist and in_scene and SceneAccess.belongs_to_scene(root, node),
	}


# --- get_unsaved_state -----------------------------------------------------------


## Returns {"scenes": [{"path", "root", "unsaved", "current"}], "scripts":
## [{"path", "unsaved"}] or null, "any_unsaved", "note"?}.
func get_unsaved_state(_params: Dictionary) -> Variant:
	var current: Node = SceneAccess.edited_root()
	var scenes: Array = []
	var any: bool = false
	for tab: Dictionary in SceneAccess.tabs():
		var root: Node = tab["root"]
		var unsaved: bool = tab["unsaved"]
		any = any or unsaved
		scenes.append({"path": SceneAccess.path_or_null(root), "root": str(root.name), "unsaved": unsaved, "current": root == current})
	var result: Dictionary = {"scenes": scenes}
	var unsaved_scripts: Variant = ScriptTabs.unsaved_paths()
	if unsaved_scripts == null:
		result["scripts"] = null
		result["note"] = "Unsaved script buffers can only be read on Godot %s or newer." % ScriptTabs.MIN_TAB_API
	else:
		var list: PackedStringArray = unsaved_scripts
		var scripts: Array = []
		for path: String in ScriptTabs.open_paths():
			var flag: bool = list.has(path)
			any = any or flag
			scripts.append({"path": path, "unsaved": flag})
		result["scripts"] = scripts
	result["any_unsaved"] = any
	return result


# --- save_all --------------------------------------------------------------------


## Returns {"saved_scenes", "saved_scripts", "skipped": [{"root", "reason"}],
## "dialogs"?}.
func save_all(_params: Dictionary) -> Variant:
	var tabs: Array[Dictionary] = SceneAccess.tabs()
	var current: Node = SceneAccess.edited_root()
	var current_index: int = -1
	var to_save: Array[String] = []
	var skipped: Array = []
	for i: int in tabs.size():
		var tab: Dictionary = tabs[i]
		var root: Node = tab["root"]
		if root == current:
			current_index = i
		if not tab["unsaved"]:
			continue
		var path: String = tab["path"]
		if path.is_empty():
			skipped.append({"root": str(root.name), "reason": "The scene has never been saved, so it has no path. Save it with save_scene and save_as."})
		else:
			to_save.append(path)
	# Saving a scene also saves the script editor's buffers (the editor's
	# save_external_data), so the unsaved scripts are listed first.
	var unsaved_scripts: Variant = ScriptTabs.unsaved_paths()
	var dialogs_before: Array[Window] = EditorUi.visible_dialogs()
	var saved_scenes: Array = []
	var switched: bool = false
	for path: String in to_save:
		var opened: Variant = await SceneAccess.open(path, _log_buffer)
		if opened is Errors.McpError:
			var err: Errors.McpError = opened
			skipped.append({"root": path, "reason": err.message})
			continue
		var opened_info: Dictionary = opened
		switched = switched or opened_info["switched"]
		var saved: Variant = await SceneCommands.save_current(path)
		if saved is Errors.McpError:
			var save_err: Errors.McpError = saved
			skipped.append({"root": path, "reason": save_err.message})
			continue
		saved_scenes.append(path)
	if switched and current != null and SceneAccess.edited_root() != current:
		if not current.scene_file_path.is_empty():
			await SceneAccess.open(current.scene_file_path, _log_buffer)
		elif current_index >= 0:
			EditorUi.select_scene_tab(current_index)
			await (Engine.get_main_loop() as SceneTree).process_frame
	var saved_scripts: Array = []
	if unsaved_scripts != null:
		var before: PackedStringArray = unsaved_scripts
		if not before.is_empty():
			var still: PackedStringArray = ScriptTabs.unsaved_paths()
			if not still.is_empty():
				var editor: ScriptEditor = ScriptTabs.editor()
				editor.call("save_all_scripts")
				await (Engine.get_main_loop() as SceneTree).process_frame
			var after: PackedStringArray = ScriptTabs.unsaved_paths()
			for path: String in before:
				if after.has(path):
					skipped.append({"root": path, "reason": "The script editor did not save this script."})
				else:
					saved_scripts.append(path)
	var result: Dictionary = {"saved_scenes": saved_scenes, "saved_scripts": saved_scripts, "skipped": skipped}
	if unsaved_scripts == null:
		result["note"] = "Script buffers are saved only on Godot %s or newer." % ScriptTabs.MIN_TAB_API
	var dialogs: Array = EditorUi.close_new_dialogs(dialogs_before)
	if not dialogs.is_empty():
		result["dialogs"] = dialogs
	return result


# --- show_editor_dock ------------------------------------------------------------


## Returns {"shown", "kind": "main_screen" | "dock" | "bottom_panel"}.
func show_editor_dock(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var wanted: String = str(name_param).strip_edges().to_lower()
	var screens: PackedStringArray = EditorUi.main_screen_names()
	if screens.is_empty():
		screens = DEFAULT_MAIN_SCREENS
	for screen: String in screens:
		if screen.to_lower() == wanted:
			var switched: bool = await switch_main_screen(screen)
			if not switched:
				return Errors.internal("The editor did not switch to the %s main screen." % screen)
			return {"shown": screen, "kind": "main_screen"}
	var docks: Array[Control] = EditorUi.docks()
	var alias: String = DOCK_ALIASES.get(wanted, "")
	for pass_name: String in [wanted, alias]:
		if pass_name.is_empty():
			continue
		for dock: Control in docks:
			if EditorUi.dock_name(dock).to_lower() == pass_name:
				dock.call("make_visible")
				await (Engine.get_main_loop() as SceneTree).process_frame
				return {
					"shown": EditorUi.dock_name(dock),
					"kind": "bottom_panel" if EditorUi.is_bottom_panel(dock) else "dock",
				}
	var available: Array = Array(screens)
	var dock_names: Array = []
	for dock: Control in docks:
		dock_names.append(EditorUi.dock_name(dock))
	dock_names.sort()
	available.append_array(dock_names)
	if docks.is_empty() and not ClassDB.class_exists(EditorUi.EDITOR_DOCK):
		return Errors.make(
			Errors.UNSUPPORTED_VERSION,
			"No main screen is called %s, and docks can only be shown on Godot %s or newer (EditorDock)." % [str(name_param), MIN_DOCK_API],
			"Main screens: %s." % ", ".join(screens),
			{"needed": MIN_DOCK_API, "available": available}
		)
	return Errors.not_found(
		"The editor has no main screen, dock or bottom panel called %s." % str(name_param),
		"Available: %s." % ", ".join(PackedStringArray(available)),
		{"available": available}
	)


## Shows a main screen and waits until the editor reports it. Returns false
## when it did not switch.
static func switch_main_screen(screen: String) -> bool:
	if EditorUi.current_main_screen() == screen:
		return true
	EditorInterface.set_main_screen_editor(screen)
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	for i: int in MAIN_SCREEN_WAIT_FRAMES:
		await tree.process_frame
		if EditorUi.current_main_screen() == screen:
			return true
	return EditorUi.current_main_screen() == screen or EditorUi.main_screen_names().is_empty()


# --- editor camera ---------------------------------------------------------------


## Returns the 3D state {"position", "rotation_degrees", "fov", "projection",
## "size"?, "near", "far", "distance", "pivot"} or the 2D state {"offset",
## "zoom"}.
func get_editor_camera(params: Dictionary) -> Variant:
	var viewport: Variant = Params.optional_enum(params, "viewport", "3d", VIEWPORTS)
	if viewport is Errors.McpError:
		return viewport
	if viewport == "2d":
		return _encode(EditorCamera.read_2d())
	return _encode(_read_3d())


func _read_3d() -> Dictionary:
	var camera: Camera3D = EditorCamera.camera_3d()
	var known: Variant = null
	if _known_distance != null and camera != null and camera.global_transform.is_equal_approx(_known_transform):
		known = _known_distance
	return EditorCamera.read_3d(known)


static func _encode(state: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for key: String in state:
		out[key] = VariantCodec.encode(state[key])
	return out


## Moves the 3D or 2D editor view. Returns the new state as get_editor_camera
## does, plus "main_screen" when the call switched the main screen.
func set_editor_camera(params: Dictionary) -> Variant:
	var viewport: Variant = Params.optional_enum(params, "viewport", "3d", VIEWPORTS)
	if viewport is Errors.McpError:
		return viewport
	if viewport == "2d":
		return await _set_2d(params)
	return await _set_3d(params)


func _vector3(params: Dictionary, key: String) -> Variant:
	if params.get(key) == null:
		return null
	var parsed: Dictionary = ValueParser.parse(params[key], TYPE_VECTOR3, PROPERTY_HINT_NONE, "", key)
	if not parsed.get("ok", false):
		return ValueParser.to_error(parsed, key)
	return parsed["value"]


func _set_3d(params: Dictionary) -> Variant:
	for key: String in ["offset", "zoom"]:
		if params.get(key) != null:
			return Errors.invalid_params("%s is a 2D view setting; pass viewport: \"2d\" to use it." % key)
	var position: Variant = _vector3(params, "position")
	if position is Errors.McpError:
		return position
	var rotation: Variant = _vector3(params, "rotation_degrees")
	if rotation is Errors.McpError:
		return rotation
	var look_at: Variant = _vector3(params, "look_at")
	if look_at is Errors.McpError:
		return look_at
	var focus: Variant = Params.optional_string(params, "focus", "")
	if focus is Errors.McpError:
		return focus
	var projection: Variant = params.get("projection")
	if projection != null and not PROJECTIONS.has(str(projection)):
		return Errors.invalid_params("projection must be one of: %s." % ", ".join(PROJECTIONS), "", {"allowed": Array(PROJECTIONS)})
	var fov: Variant = params.get("fov")
	if fov != null:
		if not (fov is float or fov is int) or Params.num(fov) < MIN_FOV or Params.num(fov) > MAX_FOV:
			return Errors.invalid_params("fov must be a number from %d to %d (degrees, vertical)." % [int(MIN_FOV), int(MAX_FOV)])
	var distance: Variant = params.get("distance")
	if distance != null and not (distance is float or distance is int):
		return Errors.invalid_params("distance must be a number.")
	var limits: Vector2 = EditorCamera.distance_limits()
	if distance != null and (Params.num(distance) < limits.x or Params.num(distance) > limits.y):
		return Errors.invalid_params("distance must be between %s and %s for the current near and far planes." % [limits.x, limits.y])
	if rotation != null and look_at != null:
		return Errors.invalid_params("Pass rotation_degrees or look_at, not both.", "look_at turns the camera towards a point; rotation_degrees sets the angles directly.")
	var has_focus: bool = not str(focus).is_empty()
	if has_focus and (position != null or look_at != null):
		return Errors.invalid_params("focus frames a node and decides the position itself; do not combine it with position or look_at.")
	if position == null and rotation == null and look_at == null and not has_focus and projection == null and fov == null and distance == null:
		return Errors.invalid_params(
			"Nothing to change: pass position, rotation_degrees, look_at, focus, distance, fov or projection.",
			"get_editor_camera returns the current view."
		)
	var focus_node: Node3D = null
	if has_focus:
		var root: Node = SceneAccess.edited_root()
		if root == null:
			return Errors.no_scene_open("focus needs an open scene.", "Open the scene that holds the node with open_scene.")
		var resolved: Variant = SceneAccess.resolve(root, str(focus), "focus")
		if resolved is Errors.McpError:
			return resolved
		if not resolved is Node3D:
			var node: Node = resolved
			return Errors.invalid_params("focus must name a 3D node; %s is a %s." % [str(focus), node.get_class()], "Use viewport: \"2d\" for 2D nodes.")
		focus_node = resolved
	if rotation != null:
		var angles: Vector3 = rotation
		if absf(angles.z) > ANGLE_EPSILON:
			return Errors.invalid_params("The editor camera cannot roll: rotation_degrees.z must be 0; got %s." % angles.z)
		if absf(angles.x) > EditorCamera.MAX_PITCH_DEGREES:
			return Errors.invalid_params("rotation_degrees.x (pitch) must be between -%s and %s; the editor does not let the view turn upside down." % [EditorCamera.MAX_PITCH_DEGREES, EditorCamera.MAX_PITCH_DEGREES])
	var switched: bool = EditorUi.current_main_screen() != "3D"
	if not await switch_main_screen("3D"):
		return Errors.internal("The editor did not switch to the 3D main screen.")
	var camera: Camera3D = EditorCamera.camera_3d()
	if camera == null or EditorUi.node_3d_surface() == null:
		return Errors.internal("The 3D editor viewport was not found.")
	var spin: SpinBox = null
	if fov != null:
		spin = EditorCamera.fov_spin_box()
		if spin == null:
			return Errors.internal("The editor's field of view setting was not found.")
	# Target camera position, pitch and yaw (degrees) and pivot distance.
	var state: Dictionary = _read_3d()
	# The eye point: the camera in a perspective view; in an orthogonal view
	# the camera node sits far behind the pivot, so the point distance in
	# front of the pivot stands in for it.
	var target_position: Vector3 = camera.global_position
	if camera.projection == Camera3D.PROJECTION_ORTHOGONAL:
		var pivot_now: Vector3 = state["pivot"]
		target_position = pivot_now + camera.global_basis.z * Params.num(state["distance"])
	var pitch: float = camera.global_rotation_degrees.x
	var yaw: float = camera.global_rotation_degrees.y
	var target_distance: Variant = distance
	if focus_node != null:
		var bounds: Dictionary = _focus_bounds(focus_node)
		var center: Vector3 = bounds["center"]
		var radius: float = bounds["radius"]
		if rotation != null:
			var given: Vector3 = rotation
			pitch = given.x
			yaw = given.y
		if target_distance == null:
			var view_fov: float = Params.num(fov) if fov != null else camera.fov
			var half_fov: float = deg_to_rad(view_fov / 2.0)
			target_distance = clampf(radius / sin(half_fov), limits.x, limits.y)
		var basis: Basis = Basis.from_euler(Vector3(deg_to_rad(pitch), deg_to_rad(yaw), 0.0))
		target_position = center + basis.z * Params.num(target_distance)
	else:
		if position != null:
			target_position = position
		if rotation != null:
			var given: Vector3 = rotation
			pitch = given.x
			yaw = given.y
		elif look_at != null:
			var point: Vector3 = look_at
			var direction: Vector3 = point - target_position
			if direction.length() < 1e-6:
				return Errors.invalid_params("look_at is where the camera is; give a point away from the camera position.")
			var dir: Vector3 = direction.normalized()
			pitch = rad_to_deg(asin(clampf(dir.y, -1.0, 1.0)))
			yaw = rad_to_deg(atan2(-dir.x, -dir.z))
			if absf(pitch) > EditorCamera.MAX_PITCH_DEGREES:
				return Errors.invalid_params("look_at is straight above or below the camera; the editor view cannot point straight up or down.")
			if target_distance == null:
				target_distance = clampf(direction.length(), limits.x, limits.y)
	if target_distance == null:
		target_distance = state.get("distance")
	var orthogonal: bool = camera.projection == Camera3D.PROJECTION_ORTHOGONAL
	if projection != null:
		orthogonal = projection == "orthogonal"
	# Without a new position, look_at or focus the pivot stays where it is,
	# so a change of projection, distance or angle keeps the view centred.
	var keeps_pivot: bool = position == null and look_at == null and focus_node == null
	var eye: Variant = null
	if not keeps_pivot:
		eye = target_position
	var problem: String = await EditorCamera.move_3d(
		eye, deg_to_rad(-pitch), deg_to_rad(-yaw), target_distance, orthogonal)
	if not problem.is_empty():
		return Errors.internal(problem, "Moving the view uses the editor's own 3D navigation; check Editor Settings > 3D > Navigation.")
	if spin != null:
		# The editor applies a new field of view at its next camera update;
		# switching the projection there and back forces one.
		spin.value = Params.num(fov)
		await EditorCamera.refresh()
	var final_distance: float = EditorCamera.last_distance
	_known_distance = final_distance
	_known_transform = camera.global_transform
	var result: Dictionary = _encode(EditorCamera.read_3d(final_distance))
	var final_pivot: Vector3 = EditorCamera.read_3d(final_distance)["pivot"]
	var miss: float = final_pivot.distance_to(EditorCamera.last_pivot)
	var turn: float = maxf(absf(angle_difference(deg_to_rad(pitch), camera.global_rotation.x)), absf(angle_difference(deg_to_rad(yaw), camera.global_rotation.y)))
	if miss > EditorCamera.POSITION_TOLERANCE * maxf(1.0, final_distance) or rad_to_deg(turn) > EditorCamera.ANGLE_TOLERANCE_DEGREES:
		return Errors.internal(
			"The view moved but did not reach the requested camera (%.4f away, %.3f degrees off)." % [miss, rad_to_deg(turn)],
			"Read the view with get_editor_camera; another input to the 3D view during the call can cause this.",
			{"state": result}
		)
	if switched:
		result["main_screen"] = "3D"
	return result


## {"center", "radius"} of a node's visual bounds (with its visual
## children), or its position and FOCUS_MIN_RADIUS.
static func _focus_bounds(node: Node3D) -> Dictionary:
	var box: AABB = AABB()
	var found: bool = false
	var stack: Array[Node] = [node]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		if current is VisualInstance3D:
			var visual: VisualInstance3D = current
			var local: AABB = visual.get_aabb()
			var world: AABB = visual.global_transform * local
			box = world if not found else box.merge(world)
			found = true
		stack.append_array(current.get_children())
	if not found:
		return {"center": node.global_position, "radius": FOCUS_MIN_RADIUS, "found": false}
	return {"center": box.get_center(), "radius": maxf(box.size.length() / 2.0, FOCUS_MIN_RADIUS), "found": true}


func _set_2d(params: Dictionary) -> Variant:
	for key: String in ["position", "rotation_degrees", "look_at", "fov", "projection", "distance"]:
		if params.get(key) != null:
			return Errors.invalid_params("%s is a 3D view setting; leave viewport out (or pass \"3d\") to use it." % key)
	var offset: Variant = null
	if params.get("offset") != null:
		var parsed: Dictionary = ValueParser.parse(params["offset"], TYPE_VECTOR2, PROPERTY_HINT_NONE, "", "offset")
		if not parsed.get("ok", false):
			return ValueParser.to_error(parsed, "offset")
		offset = parsed["value"]
	var zoom: Variant = params.get("zoom")
	if zoom != null and (not (zoom is float or zoom is int) or Params.num(zoom) < MIN_ZOOM or Params.num(zoom) > MAX_ZOOM):
		return Errors.invalid_params("zoom must be a number from %s to %s (1 is 100%%)." % [MIN_ZOOM, MAX_ZOOM])
	var focus: Variant = Params.optional_string(params, "focus", "")
	if focus is Errors.McpError:
		return focus
	var has_focus: bool = not str(focus).is_empty()
	if has_focus and offset != null:
		return Errors.invalid_params("focus centres the view on a node; do not combine it with offset.")
	if offset == null and zoom == null and not has_focus:
		return Errors.invalid_params("Nothing to change: pass offset, zoom or focus.", "get_editor_camera with viewport \"2d\" returns the current view.")
	var focus_point: Variant = null
	if has_focus:
		var root: Node = SceneAccess.edited_root()
		if root == null:
			return Errors.no_scene_open("focus needs an open scene.", "Open the scene that holds the node with open_scene.")
		var resolved: Variant = SceneAccess.resolve(root, str(focus), "focus")
		if resolved is Errors.McpError:
			return resolved
		if resolved is Node2D:
			var node_2d: Node2D = resolved
			focus_point = node_2d.global_position
		elif resolved is Control:
			var control: Control = resolved
			focus_point = control.get_global_rect().get_center()
		else:
			var node: Node = resolved
			return Errors.invalid_params("focus must name a 2D node or a Control; %s is a %s." % [str(focus), node.get_class()])
	var switched: bool = EditorUi.current_main_screen() != "2D"
	if not await switch_main_screen("2D"):
		return Errors.internal("The editor did not switch to the 2D main screen.")
	await EditorCamera.settle()
	if EditorUi.canvas_item_editor() == null:
		return Errors.internal("The 2D editor was not found.")
	if zoom != null:
		await EditorCamera.set_zoom_2d(Params.num(zoom))
	if focus_point != null:
		var editor: Control = EditorUi.canvas_item_editor()
		editor.call("center_at", focus_point)
		await EditorCamera.settle()
	elif offset != null:
		var wanted_offset: Vector2 = offset
		var moved: bool = await EditorCamera.set_offset_2d(wanted_offset)
		if not moved:
			return Errors.internal("The 2D view could not be moved (CanvasItemEditor.center_at is missing).")
	var result: Dictionary = _encode(EditorCamera.read_2d())
	if switched:
		result["main_screen"] = "2D"
	return result


# --- set_auto_dismiss --------------------------------------------------------------


## Returns {"enabled", "action", "dismissed": [...]}.
func set_auto_dismiss(params: Dictionary) -> Variant:
	var enabled: Variant = params.get("enabled")
	if enabled != null and not enabled is bool:
		return Errors.invalid_params("enabled must be true or false.")
	var action: Variant = Params.optional_enum(params, "action", _watcher.action, DialogWatcher.ACTIONS)
	if action is Errors.McpError:
		return action
	var new_enabled: bool = _watcher.enabled if enabled == null else enabled == true
	_watcher.configure(new_enabled, str(action))
	return {"enabled": _watcher.enabled, "action": _watcher.action, "dismissed": _watcher.records()}
