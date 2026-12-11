@tool
extends RefCounted
## Shader material tools: assign_shader_material, set_shader_param,
## get_shader_params.
##
## A material built into the edited scene is changed as one step of the
## scene's history, like update_property. A material saved in its own file
## (reached through a node or named with resource) is a shared resource:
## changing it is one step of the editor's global history and saves the
## file, as edit_resource does. With game: true the parameters are read or
## set in the running game through the game bridge (no undo, not saved).

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const ShaderParams := preload("res://addons/godot_mcp_max/core/shader_params.gd")
const ShaderSource := preload("res://addons/godot_mcp_max/core/shader_source.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const GameSession := preload("res://addons/godot_mcp_max/core/game_session.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const ShaderCommands := preload("res://addons/godot_mcp_max/commands/shader_commands.gd")

const GAME_CALL_TIMEOUT_MS: int = 10000
const MAX_INSTANCE: int = 63

var _log_buffer: LogBuffer = null
var _session: GameSession = null


func _init(log_buffer: LogBuffer, session: GameSession) -> void:
	_log_buffer = log_buffer
	_session = session


func register(router: CommandRouter) -> void:
	router.register("assign_shader_material", assign_shader_material)
	router.register("set_shader_param", set_shader_param)
	router.register("get_shader_params", get_shader_params)


func _target_node(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	return {"root": root, "node": resolved, "flags": info["flags"]}


static func _merge_flags(result: Dictionary, flags: Variant) -> Dictionary:
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


## Forwards a call to the running game. Returns the game's result or an
## error (game_not_running when no game runs).
func _game_call(method: String, params: Dictionary) -> Variant:
	var instance: Variant = Params.optional_int(params, "instance", 0, 0, MAX_INSTANCE)
	if instance is Errors.McpError:
		return instance
	var forwarded: Dictionary = params.duplicate()
	for key: String in ["game", "instance", "scene"]:
		forwarded.erase(key)
	return await _session.call_game(method, forwarded, GAME_CALL_TIMEOUT_MS, Params.whole(instance))


## The file a material is saved in when it is not built into the scene of
## root ("" when it is built in).
static func _own_file(material: Resource, root: Node) -> String:
	var file: String = material.resource_path.get_slice("::", 0)
	if file.is_empty() or (root != null and file == root.scene_file_path):
		return ""
	return file


## Checks that a material saved in file can be changed and saved there.
## Returns the resource to save (the file's own resource) or an error.
func _file_owner(material: Resource, file: String) -> Variant:
	if not material.resource_path.contains("::"):
		return material
	var extension: String = file.get_extension().to_lower()
	if ResourceFiles.SCENE_EXTENSIONS.has(extension):
		return Errors.invalid_params(
			"The material is built into the scene %s; change it there." % file,
			"Open %s and address the material through its node." % file,
			{"resource": file}
		)
	if ResourceFiles.is_imported(file):
		return Errors.invalid_params(
			"The material is part of the imported asset %s; its changes would be lost on the next import." % file,
			"Extract the material to its own file in the asset's import settings, or override it on the node with assign_shader_material.",
			{"resource": file}
		)
	var owner: Resource = ResourceLoader.load(file)
	if owner == null:
		return Errors.internal("Could not load %s, the file the material is saved in." % file)
	return owner


# --- addressing ------------------------------------------------------------------


## The material a set_shader_param or get_shader_params call addresses in
## the editor. Returns {"material", "summary", "root"?, "node"?, "flags"?,
## "file" ("" when built into the scene)} or an error.
func _address(params: Dictionary) -> Variant:
	var resource_param: Variant = Params.optional_string(params, "resource", "")
	if resource_param is Errors.McpError:
		return resource_param
	var target_param: Variant = Params.optional_string(params, "target", "")
	if target_param is Errors.McpError:
		return target_param
	var resource_text: String = resource_param
	if not resource_text.is_empty():
		if params.get("path") != null or params.get("target") != null:
			return Errors.invalid_params("Pass either resource (a material file) or path (a node) with target, not both.")
		var checked: Variant = ResourceFiles.existing_path(resource_text, false)
		if checked is Errors.McpError:
			return checked
		var file: String = checked
		var not_ready: Errors.McpError = await EditorFiles.wait_until_ready()
		if not_ready != null:
			return not_ready
		var loaded: Resource = ResourceLoader.load(file)
		if not loaded is ShaderMaterial:
			return Errors.invalid_params(
				"%s is a %s, not a ShaderMaterial." % [file, loaded.get_class() if loaded != null else "file Godot cannot load"],
				"resource must name a ShaderMaterial file (.tres or .material)."
			)
		var material: ShaderMaterial = loaded
		var summary: Dictionary = ShaderParams.summary(material)
		return {"material": material, "summary": summary, "file": file}
	if params.get("path") == null:
		return Errors.invalid_params("Pass path (a node, with an optional target) or resource (a material file).")
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	var node_label: String = SceneAccess.node_path(root, node)
	var found: Variant = ShaderParams.find_material(node, str(target_param), node_label)
	if found is Errors.McpError:
		return found
	var target: Dictionary = found
	var material_found: ShaderMaterial = target["material"]
	var node_summary: Dictionary = ShaderParams.summary(material_found)
	node_summary["node"] = node_label
	node_summary["target"] = target["target"]
	return {
		"material": material_found,
		"summary": node_summary,
		"root": root,
		"node": node,
		"flags": info["flags"],
		"file": _own_file(material_found, root),
	}


# --- get_shader_params -----------------------------------------------------------


## Returns {"material", "shader", "params": [...]}.
func get_shader_params(params: Dictionary) -> Variant:
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	if game == true:
		return await _game_call("get_shader_params", params)
	var addressed: Variant = await _address(params)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var material: ShaderMaterial = info["material"]
	var shader: Shader = material.shader
	var result: Dictionary = {
		"material": info["summary"],
		"shader": null,
		"params": ShaderParams.material_params(material),
	}
	if shader != null:
		result["shader"] = shader.resource_path
	return _merge_flags(result, info.get("flags"))


# --- set_shader_param --------------------------------------------------------------


## Returns {"material", "changes": [{"param", "old_value", "value", "type",
## "reset"?, "unchanged"?}]} plus the edit fields ("scene", "unsaved" for a
## material in the scene; "resource", "saved" for a material file;
## "undo_action").
func set_shader_param(params: Dictionary) -> Variant:
	var game: Variant = Params.optional_bool(params, "game", false)
	if game is Errors.McpError:
		return game
	var requested: Variant = ShaderParams.requested_params(params)
	if requested is Errors.McpError:
		return requested
	if game == true:
		return await _game_call("set_shader_param", params)
	var addressed: Variant = await _address(params)
	if addressed is Errors.McpError:
		return addressed
	var info: Dictionary = addressed
	var material: ShaderMaterial = info["material"]
	var summary: Dictionary = info["summary"]
	var label: String = str(summary.get("node", summary.get("path", "the material")))
	var values: Dictionary = requested
	var planned: Variant = ShaderParams.plan_params(material, values, label)
	if planned is Errors.McpError:
		return planned
	var plans: Array = planned
	var file: String = info["file"]
	var save_target: Resource = null
	if not file.is_empty():
		var owner: Variant = _file_owner(material, file)
		if owner is Errors.McpError:
			return owner
		save_target = owner
		var writable: Variant = Paths.check_writable(file)
		if writable is Errors.McpError:
			return writable
	var changed: Array = []
	for plan: Dictionary in plans:
		if not plan["unchanged"]:
			changed.append(plan)
	var fields: Dictionary = {}
	var name_label: String = "%d shader parameters" % changed.size()
	if changed.size() == 1:
		var only: Dictionary = changed[0]
		name_label = str(only["param"])
	var root: Node = info.get("root")
	if file.is_empty():
		if changed.is_empty():
			fields = {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
		else:
			var step: Undo.Step = Undo.begin("Set %s on %s" % [name_label, label], root)
			for plan: Dictionary in changed:
				_record(step.manager, material, plan)
			fields = step.commit()
	else:
		fields = {"resource": file, "saved": false, "undo_action": null}
		if not changed.is_empty():
			var action: String = "Set %s on %s" % [name_label, file.get_file()]
			var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
			var saver: ResourceFiles.Saver = ResourceFiles.Saver.new()
			manager.create_action(action, UndoRedo.MERGE_DISABLE, save_target)
			for plan: Dictionary in changed:
				_record(manager, material, plan)
			manager.add_do_method(saver, "save", save_target, file)
			manager.add_undo_method(saver, "save", save_target, file)
			manager.commit_action()
			if saver.last_error != OK:
				return Errors.internal(
					"The parameters were changed in the editor but %s could not be saved: %s." % [file, error_string(saver.last_error)],
					"Check that the file is writable; the change is on the undo history.",
					{"resource": file, "undo_action": action}
				)
			fields = {"resource": file, "saved": true, "undo_action": action}
	var changes: Array = []
	for plan: Dictionary in plans:
		changes.append(ShaderParams.change_entry(material, plan))
	var result: Dictionary = {"material": summary, "changes": changes}
	result.merge(fields)
	return _merge_flags(result, info.get("flags"))


static func _record(manager: EditorUndoRedoManager, material: ShaderMaterial, plan: Dictionary) -> void:
	manager.add_do_method(material, "set_shader_parameter", plan["param"], plan["new"])
	manager.add_undo_method(material, "set_shader_parameter", plan["param"], plan["old"])


# --- assign_shader_material ----------------------------------------------------------


## Returns {"path", "target", "shader", "material", "shared", "replaced",
## "params_set"} plus the edit fields.
func assign_shader_material(params: Dictionary) -> Variant:
	var shader_param: Variant = Params.required_string(params, "shader")
	if shader_param is Errors.McpError:
		return shader_param
	var target_param: Variant = Params.optional_string(params, "target", "")
	if target_param is Errors.McpError:
		return target_param
	var share: Variant = Params.optional_bool(params, "share", false)
	if share is Errors.McpError:
		return share
	var requested: Dictionary = {}
	if params.get("params") != null:
		var raw: Variant = ShaderParams.requested_params({"params": params["params"]})
		if raw is Errors.McpError:
			return raw
		requested = raw
	var shader_path: Variant = ShaderCommands.shader_path(str(shader_param), false, false)
	if shader_path is Errors.McpError:
		return shader_path
	var shader_file: String = shader_path
	if not FileAccess.file_exists(shader_file):
		return Paths.not_found(shader_file, "shader")
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	var node_label: String = SceneAccess.node_path(root, node)
	var loaded: Resource = ResourceLoader.load(shader_file)
	if not loaded is Shader:
		return Errors.invalid_params("%s could not be loaded as a shader." % shader_file, "Check it with read_shader.")
	var shader: Shader = loaded
	var shader_type: String = ShaderSource.shader_type(shader.code)["type"]
	var target_text: String = target_param
	if target_text.strip_edges().is_empty():
		target_text = ShaderParams.default_target(node, shader_type)
		if target_text.is_empty():
			# The node's own material target, so a shader of the wrong type is
			# reported as such.
			for other: String in ["spatial", "canvas_item", "particles", "fog"]:
				target_text = ShaderParams.default_target(node, other)
				if not target_text.is_empty():
					break
		if target_text.is_empty():
			var names: Array = []
			for entry: Dictionary in ShaderParams.targets_of(node):
				names.append(entry["target"])
			return Errors.invalid_params(
				"%s (a %s) has no default target for a %s shader." % [node_label, node.get_class(), shader_type if not shader_type.is_empty() else "shader without a valid shader_type"],
				"Name the material with target (targets of this node: %s)." % (", ".join(PackedStringArray(names)) if not names.is_empty() else "none; the node cannot take a material"),
				{"targets": names, "shader_type": shader_type}
			)
	var target_found: Variant = ShaderParams.resolve_target(node, target_text, node_label)
	if target_found is Errors.McpError:
		return target_found
	var target: Dictionary = target_found
	var expected: String = ShaderParams.expected_shader_type(node, target)
	if not expected.is_empty() and not shader_type.is_empty() and expected != shader_type:
		return Errors.invalid_params(
			"%s of %s takes a %s shader; %s is a %s shader." % [target["target"], node_label, expected, shader_file, shader_type],
			"Use a shader with shader_type %s, or another target." % expected,
			{"target": target["target"], "expected_shader_type": expected, "shader_type": shader_type}
		)
	var holder: Object = target["object"]
	var property: String = target["property"]
	if holder is Resource and holder != node:
		var holder_file: String = _own_file(holder as Resource, root)
		if not holder_file.is_empty():
			return Errors.invalid_params(
				"%s goes through a resource saved in its own file (%s); assigning there would change every scene that uses the file." % [target["path"], holder_file],
				"Use a node target such as material_override or surface_<n>, or give the node its own resource with add_resource.",
				{"target": target["target"], "resource": holder_file}
			)
	var old_value: Variant = holder.get(property)
	var material: ShaderMaterial = null
	var shared: bool = false
	if share == true:
		material = _find_shared(root, shader)
		shared = material != null
	if material == null:
		material = ShaderMaterial.new()
		material.shader = shader
	var plans: Array = []
	if not requested.is_empty():
		var planned: Variant = ShaderParams.plan_params(material, requested, "the new material" if not shared else "the shared material")
		if planned is Errors.McpError:
			return planned
		plans = planned
	if shared and not _own_file(material, root).is_empty() and not plans.is_empty():
		return Errors.invalid_params(
			"The shared material is saved in its own file (%s); set its parameters with set_shader_param and resource." % material.resource_path,
			"Assign without params, then call set_shader_param with resource: %s." % material.resource_path
		)
	var step: Undo.Step = Undo.begin("Assign %s to %s" % [shader_file.get_file(), node_label], root)
	if shared:
		for plan: Dictionary in plans:
			_record(step.manager, material, plan)
	else:
		for plan: Dictionary in plans:
			material.set_shader_parameter(str(plan["param"]), plan["new"])
	step.manager.add_do_property(holder, property, material)
	step.manager.add_undo_property(holder, property, old_value)
	if not shared:
		step.manager.add_do_reference(material)
	var fields: Dictionary = step.commit()
	var params_set: Array = []
	for plan: Dictionary in plans:
		params_set.append(ShaderParams.change_entry(material, plan))
	var replaced: Variant = null
	if old_value is Material:
		var old_material: Material = old_value
		replaced = ShaderParams.summary(old_material)
	var result: Dictionary = {
		"path": node_label,
		"target": target["target"],
		"shader": shader_file,
		"material": ShaderParams.summary(material),
		"shared": shared,
		"replaced": replaced,
		"params_set": params_set,
	}
	result.merge(fields)
	return _merge_flags(result, info["flags"])


## A ShaderMaterial with shader that a node of the scene of root uses, or
## null: the first in tree order that is built into the scene, else the
## first saved in its own file.
static func _find_shared(root: Node, shader: Shader) -> ShaderMaterial:
	var nodes: Array[Node] = []
	_collect_scene_nodes(root, root, nodes)
	var in_file: ShaderMaterial = null
	for node: Node in nodes:
		var found: Variant = _shader_material_on(node, shader)
		if found == null:
			continue
		var material: ShaderMaterial = found
		if _own_file(material, root).is_empty():
			return material
		if in_file == null:
			in_file = material
	return in_file


static func _collect_scene_nodes(root: Node, node: Node, out: Array[Node]) -> void:
	out.append(node)
	for child: Node in node.get_children():
		if child.owner == root:
			_collect_scene_nodes(root, child, out)


static func _shader_material_on(node: Node, shader: Shader) -> Variant:
	for entry: Dictionary in ShaderParams.targets_of(node):
		var value: Variant = node.get(str(entry["property"]))
		if value is ShaderMaterial:
			var held: ShaderMaterial = value
			if held.shader == shader:
				return held
	if node is MeshInstance3D:
		var mesh: Mesh = (node as MeshInstance3D).mesh
		if mesh != null:
			for i: int in mesh.get_surface_count():
				var surface: Material = mesh.surface_get_material(i)
				if surface is ShaderMaterial and (surface as ShaderMaterial).shader == shader:
					return surface
	return null
