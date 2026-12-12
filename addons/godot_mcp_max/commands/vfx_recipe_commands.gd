@tool
extends RefCounted
## VFX recipe tools: create_vfx and set_vfx_params.
##
## create_vfx builds a recipe (core/vfx_builder.gd) into nodes. By default
## the effect is saved as its own scene, res://vfx/<name>.tscn, and an
## instance of it is added to the edited scene; with as_scene false the
## nodes are added to the edited scene itself. Either way the root of the
## effect carries the controller script (templates/vfx_effect.gd, copied to
## res://vfx/vfx_effect.gd) and the recipe name and parameters as metadata.
##
## set_vfx_params rebuilds the effect in memory twice, with the parameters
## it has and with the new ones, and changes only the values that differ
## between the two builds. A value the person changed by hand (it differs
## from what the tool wrote) is kept; when the new parameters would change
## it too, that is reported as a conflict. An effect saved as its own scene
## is changed in that file (every instance changes with it): one step of
## the editor's global history that writes the file both ways. An effect
## built into the scene is changed as one step of the scene's history.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const EditorFiles := preload("res://addons/godot_mcp_max/core/editor_files.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const RendererInfo := preload("res://addons/godot_mcp_max/core/renderer_info.gd")
const VisualBatch := preload("res://addons/godot_mcp_max/core/visual_batch.gd")
const VfxCatalogue := preload("res://addons/godot_mcp_max/core/vfx_catalogue.gd")
const VfxBuilder := preload("res://addons/godot_mcp_max/core/vfx_builder.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")
const VisualSceneCommands := preload("res://addons/godot_mcp_max/commands/visual_scene_commands.gd")
const VfxCommands := preload("res://addons/godot_mcp_max/commands/vfx_commands.gd")
const SceneCommands := preload("res://addons/godot_mcp_max/commands/scene_commands.gd")

const VFX_DIR: String = "res://vfx"
const SHADER_DIR: String = "res://vfx/shaders"
const CONTROLLER_TEMPLATE: String = "res://addons/godot_mcp_max/templates/vfx_effect.gd"
const CONTROLLER_PATH: String = "res://vfx/vfx_effect.gd"
## Properties flatten() leaves out: they are not values of the effect.
const SKIPPED: PackedStringArray = ["script", "resource_local_to_scene", "resource_name", "resource_path", "resource_scene_unique_id"]
const MAX_DEPTH: int = 8
## Starts the flatten() value of an object property: MARK + "<Class>" for a
## resource built into the effect, MARK + its path for a saved one.
const MARK: String = "\u0001"

var _log_buffer: LogBuffer = null
var _vfx: VfxCommands = null


func _init(log_buffer: LogBuffer, vfx: VfxCommands) -> void:
	_log_buffer = log_buffer
	_vfx = vfx


func register(router: CommandRouter) -> void:
	router.register("create_vfx", create_vfx)
	router.register("set_vfx_params", set_vfx_params)


## The recipe of name, or an error listing the recipes.
static func find_recipe(name: String) -> Variant:
	var recipe: Variant = VfxCatalogue.recipe(name)
	if recipe == null:
		var names: PackedStringArray = VfxCatalogue.recipe_names()
		return Errors.not_found(
			"There is no VFX recipe %s." % name,
			"Recipes: %s. list_vfx_recipes describes them." % ", ".join(names),
			{"recipe": name, "recipes": Array(names)}
		)
	return recipe


## Template names the layers of a recipe use (alternatives included).
static func shader_names(recipe: Dictionary) -> PackedStringArray:
	var out: PackedStringArray = PackedStringArray()
	var recipe_layers: Array = recipe.get("layers", [])
	var layers: Array = recipe_layers.duplicate()
	var alternatives: Dictionary = recipe.get("alternatives", {})
	layers.append_array(alternatives.values())
	for layer: Dictionary in layers:
		if layer.has("shader") and not out.has(str(layer["shader"])):
			out.append(str(layer["shader"]))
	return out


## Writes the files a recipe needs (controller script, shaders and their
## textures) unless they are there. Returns {"controller": Script,
## "shaders": {template: {"shader", "textures"}}, "created": [...],
## "notes": [...]} or an error.
func prepare_files(recipe: Dictionary) -> Variant:
	var created: Array = []
	var notes: Array = []
	var copied: Variant = await _vfx.copy_script(CONTROLLER_TEMPLATE, CONTROLLER_PATH)
	if copied is Errors.McpError:
		return copied
	var copied_info: Dictionary = copied
	if copied_info["created"]:
		created.append(CONTROLLER_PATH)
	if copied_info["kept"]:
		notes.append("%s differs from the library's controller (changed by hand?); it was kept as it is." % CONTROLLER_PATH)
	var controller: Script = ResourceLoader.load(CONTROLLER_PATH, "Script")
	if controller == null:
		return Errors.internal("%s does not load as a script." % CONTROLLER_PATH)
	var shaders: Dictionary = {}
	for template_name: String in shader_names(recipe):
		var found: Variant = VfxCommands.find_template(template_name)
		if found is Errors.McpError:
			return found
		var entry: Dictionary = found
		var path: String = "%s/%s.gdshader" % [SHADER_DIR, template_name]
		var written: Variant = await _vfx.write_text_file(path, VfxCatalogue.project_source(entry), false, true)
		if written is Errors.McpError:
			return written
		var written_info: Dictionary = written
		if written_info["written"]:
			created.append(path)
		if written_info["kept"]:
			notes.append("%s was already there with other code; it was kept and used as it is." % path)
		var shader: Shader = ResourceLoader.load(path, "Shader")
		if shader == null:
			return Errors.internal("%s does not load as a shader." % path)
		var textures: Variant = await _vfx.make_textures(entry, path, {}, false)
		if textures is Errors.McpError:
			return textures
		var textures_info: Dictionary = textures
		var texture_files: Array = textures_info["created"]
		created.append_array(texture_files)
		shaders[template_name] = {"shader": shader, "textures": textures_info["textures"]}
	return {"controller": controller, "shaders": shaders, "created": created, "notes": notes}


static func _snake(text: String) -> String:
	return text.to_snake_case()


## [{"path", "type", "role"}] of the nodes under an effect root.
static func node_list(root: Node, effect: Node) -> Array:
	var out: Array = [{"path": SceneAccess.node_path(root, effect), "type": effect.get_class(), "role": "controller"}]
	for child: Node in effect.get_children():
		out.append({"path": SceneAccess.node_path(root, child), "type": child.get_class(), "role": str(child.get_meta(VfxBuilder.META_ROLE, ""))})
	return out


# --- create_vfx ----------------------------------------------------------------------


## Returns {"recipe", "path", "effect_scene"?, "nodes", "created", "params",
## "duration", "one_shot", "play", "renderer", "fallback"?, "notes",
## "warnings"} plus the edit fields.
func create_vfx(params: Dictionary) -> Variant:
	var recipe_param: Variant = Params.required_string(params, "recipe")
	if recipe_param is Errors.McpError:
		return recipe_param
	var found: Variant = find_recipe(str(recipe_param))
	if found is Errors.McpError:
		return found
	var recipe: Dictionary = found
	var raw_values: Variant = params.get("params", {})
	if raw_values == null:
		raw_values = {}
	if not raw_values is Dictionary:
		return Errors.invalid_params("params must be an object of parameter name to value.")
	var user_params: Dictionary = raw_values
	var normalized: Variant = VfxBuilder.normalize(recipe, user_params)
	if normalized is Errors.McpError:
		return normalized
	var values: Dictionary = normalized
	var as_scene: Variant = Params.optional_bool(params, "as_scene", true)
	if as_scene is Errors.McpError:
		return as_scene
	var overwrite: Variant = Params.optional_bool(params, "overwrite", false)
	if overwrite is Errors.McpError:
		return overwrite
	var one_shot: bool = recipe.get("one_shot", false) == true
	var autoplay: Variant = Params.optional_bool(params, "autoplay", not one_shot)
	if autoplay is Errors.McpError:
		return autoplay
	var dimension: int = 2 if str(recipe.get("dimension", "3d")) == "2d" else 3
	var position: Variant = null
	if params.get("position") != null:
		if dimension == 3:
			position = VisualSceneCommands.parse_vector3(params["position"], "position")
		else:
			var parsed: Dictionary = preload("res://addons/godot_mcp_max/core/value_parser.gd").parse(params["position"], TYPE_VECTOR2, PROPERTY_HINT_NONE, "", "position")
			position = parsed["value"] if parsed["ok"] else Errors.invalid_params("position must be [x, y] in pixels for a 2D effect.")
		if position is Errors.McpError:
			return position
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var parent_result: Variant = VisualSceneCommands.parent_node(root, params)
	if parent_result is Errors.McpError:
		return parent_result
	var parent: Node = parent_result
	if dimension == 3 and not parent is Node3D and not (parent == root and not root is CanvasItem):
		return Errors.invalid_params(
			"%s is a 3D effect; its parent %s is a %s." % [recipe["name"], SceneAccess.node_path(root, parent), parent.get_class()],
			"Put it under a Node3D, or pick a 2D recipe (list_vfx_recipes with for: \"2d\")."
		)
	if dimension == 2 and not parent is CanvasItem:
		return Errors.invalid_params(
			"%s is a 2D effect; its parent %s is a %s." % [recipe["name"], SceneAccess.node_path(root, parent), parent.get_class()],
			"Put it under a Node2D or a CanvasLayer's child, or pick a 3D recipe."
		)
	var name_result: Variant = VisualSceneCommands.new_name(params, parent, str(recipe["name"]).to_pascal_case())
	if name_result is Errors.McpError:
		return name_result
	var node_name: String = name_result
	var scene_path: String = ""
	if as_scene == true:
		var path_param: Variant = Params.optional_string(params, "scene_path", "%s/%s.tscn" % [VFX_DIR, _snake(node_name)])
		if path_param is Errors.McpError:
			return path_param
		var checked: Variant = Paths.check_writable(str(path_param))
		if checked is Errors.McpError:
			return checked
		scene_path = checked
		if scene_path.get_extension() != "tscn":
			return Errors.invalid_params("scene_path must name a .tscn file; got %s." % scene_path)
		if Paths.file_exists(scene_path) and overwrite != true:
			return Errors.already_exists(
				"%s already exists." % scene_path,
				"Pass overwrite: true to replace it, scene_path for another file, or add the existing effect with add_scene_instance.",
				{"path": scene_path}
			)
		if root.scene_file_path == scene_path:
			return Errors.invalid_params("scene_path is the scene being edited; the effect needs its own file.")
	elif params.get("scene_path") != null:
		return Errors.invalid_params("scene_path goes with as_scene true.")
	var prepared: Variant = await prepare_files(recipe)
	if prepared is Errors.McpError:
		return prepared
	var files: Dictionary = prepared
	var created: Array = files["created"]
	var notes: Array = files["notes"]
	var renderer: String = VfxCatalogue.renderer_key(RendererInfo.method())
	var holder: Node = Node.new()
	var build_batch: VisualBatch = VisualBatch.new(holder if as_scene == true else root)
	var controller: Script = files["controller"]
	var shaders: Dictionary = files["shaders"]
	var built: Variant = VfxBuilder.build(recipe, values, user_params, build_batch, controller, shaders, renderer)
	holder.free()
	if built is Errors.McpError:
		return built
	var build_info: Dictionary = built
	var effect: Node = build_info["root"]
	effect.name = node_name
	var batch: VisualBatch = VisualBatch.new(root)
	var placed: Node = effect
	if as_scene == true:
		_own(effect, effect)
		var packed: PackedScene = PackedScene.new()
		var packed_err: Error = packed.pack(effect)
		effect.free()
		if packed_err != OK:
			return Errors.internal("Could not pack the effect: %s." % error_string(packed_err))
		var dir_error: Error = DirAccess.make_dir_recursive_absolute(scene_path.get_base_dir())
		if dir_error != OK:
			return Errors.internal("Could not create the folder %s: %s." % [scene_path.get_base_dir(), error_string(dir_error)])
		var save_err: Error = ResourceSaver.save(packed, scene_path)
		if save_err != OK:
			return Errors.internal("Could not save %s: %s." % [scene_path, error_string(save_err)])
		await EditorFiles.file_written(scene_path)
		created.append(scene_path)
		var loaded: PackedScene = ResourceLoader.load(scene_path, "PackedScene", ResourceLoader.CACHE_MODE_REPLACE)
		if loaded == null:
			return Errors.internal("%s was saved but does not load." % scene_path)
		placed = loaded.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
		placed.name = node_name
	if autoplay != true:
		placed.set("autoplay", false)
		placed.set("auto_free", false)
		if not one_shot:
			for emitter: Node in _emitters(placed):
				emitter.set("emitting", false)
	if position != null:
		placed.set("position", position)
	batch.add_node(parent, placed)
	var fields: Variant = batch.commit("Add VFX %s" % node_name)
	if fields is Errors.McpError:
		return fields
	var path: String = SceneAccess.node_path(root, placed)
	var play: String = ""
	if one_shot:
		play = "get_node(\"%s\").play()  # or spawn a copy that plays and frees itself: add_child(preload(\"%s\").instantiate())" % [path, scene_path] if as_scene == true else "get_node(\"%s\").play()" % path
	else:
		play = "get_node(\"%s\").play()  # stop() ends it" % path
	if one_shot and autoplay != true:
		notes.append("The effect waits for play() (autoplay is off on this copy). The saved effect scene plays by itself when it enters the tree, so spawned copies need no call.")
	if one_shot:
		notes.append("One-shot particle systems are saved off and its lights dark; play() starts them. capture_time_sequence on %s shows its frames in the editor." % path)
	var recipe_notes: Array = recipe.get("notes", [])
	notes.append_array(recipe_notes)
	var result: Dictionary = {
		"recipe": recipe["name"],
		"path": path,
		"nodes": node_list(root, placed),
		"created": created,
		"params": _encoded(values),
		"duration": build_info["duration"],
		"one_shot": one_shot,
		"autoplay": autoplay,
		"play": play,
		"renderer": RendererInfo.describe(),
		"notes": notes,
		"warnings": build_info["warnings"],
	}
	if as_scene == true:
		result["effect_scene"] = scene_path
	var fallback: Array = build_info["fallback"]
	if not fallback.is_empty():
		result["fallback"] = build_info["fallback"]
	return VisualSceneCommands.finish(result, fields, info["flags"])


static func _own(node: Node, owner: Node) -> void:
	for child: Node in node.get_children():
		child.owner = owner
		_own(child, owner)


static func _emitters(effect: Node) -> Array[Node]:
	var out: Array[Node] = []
	for cls: String in ["GPUParticles3D", "GPUParticles2D", "CPUParticles3D", "CPUParticles2D"]:
		out.append_array(effect.find_children("*", cls, true, false))
	return out


static func _encoded(values: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for key: Variant in values:
		out[key] = VfxCatalogue.encode(values[key])
	return out


# --- set_vfx_params ------------------------------------------------------------------


## Returns {"path", "recipe", "changed": [{"node", "property", "old_value",
## "value"}], "conflicts", "added", "removed", "params", "dry_run",
## "file"?} plus the edit fields (or the file fields of a saved effect).
func set_vfx_params(params: Dictionary) -> Variant:
	var path_param: Variant = Params.required_string(params, "path")
	if path_param is Errors.McpError:
		return path_param
	var raw_values: Variant = params.get("params")
	if not raw_values is Dictionary or str(raw_values) == "{}":
		return Errors.invalid_params("params is required: the parameters to change, for example {\"scale\": 2}.")
	var dry_run: Variant = Params.optional_bool(params, "dry_run", false)
	if dry_run is Errors.McpError:
		return dry_run
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), "path")
	if resolved is Errors.McpError:
		return resolved
	var node: Node = resolved
	var label: String = SceneAccess.node_path(root, node)
	if not node.has_meta(VfxBuilder.META_RECIPE):
		return Errors.invalid_params(
			"%s is not an effect made by create_vfx (it has no %s metadata)." % [label, VfxBuilder.META_RECIPE],
			"Pass the root node of an effect create_vfx made."
		)
	var found: Variant = find_recipe(str(node.get_meta(VfxBuilder.META_RECIPE)))
	if found is Errors.McpError:
		return found
	var recipe: Dictionary = found
	var stored_params: Dictionary = node.get_meta(VfxBuilder.META_PARAMS, {})
	var old_user: Dictionary = stored_params.duplicate(true)
	var new_user: Dictionary = old_user.duplicate(true)
	var changes: Dictionary = raw_values
	for key: Variant in changes:
		if changes[key] == null:
			new_user.erase(key)
		else:
			new_user[key] = changes[key]
	if changes.has("color") and changes["color"] != null:
		new_user.erase("colors")
	if changes.has("colors") and changes["colors"] != null:
		new_user.erase("color")
	var old_normalized: Variant = VfxBuilder.normalize(recipe, old_user)
	if old_normalized is Errors.McpError:
		return old_normalized
	var new_normalized: Variant = VfxBuilder.normalize(recipe, new_user)
	if new_normalized is Errors.McpError:
		return new_normalized
	var old_values: Dictionary = old_normalized
	var new_values: Dictionary = new_normalized
	# An instance of an effect scene is changed in that scene: opened in
	# the editor, edited as one step of its history and saved, which the
	# editor follows by updating every instance in the open scenes.
	var file: String = ""
	if node != root:
		file = node.scene_file_path
	if not file.is_empty() and root.scene_file_path.is_empty():
		return Errors.invalid_params(
			"%s is an instance of %s in a scene that has never been saved; the effect scene has to be opened to change it, and this scene could not be switched back to." % [label, file],
			"Save this scene first (save_scene), or call set_vfx_params with scene: \"%s\" and path: \".\"." % file
		)
	var prepared: Variant = await prepare_files(recipe)
	if prepared is Errors.McpError:
		return prepared
	var files: Dictionary = prepared
	var renderer: String = VfxCatalogue.renderer_key(RendererInfo.method())
	var old_made: Variant = _build_copy(recipe, old_values, old_user, files, renderer)
	if old_made is Errors.McpError:
		return old_made
	var old_build: Node = old_made
	var new_made: Variant = _build_copy(recipe, new_values, new_user, files, renderer)
	if new_made is Errors.McpError:
		old_build.free()
		return new_made
	var new_build: Node = new_made
	var plan: Dictionary = diff(old_build, new_build, node)
	var result: Dictionary = {
		"path": label,
		"recipe": recipe["name"],
		"changed": _changes_out(plan),
		"conflicts": _conflicts_out(plan),
		"added": plan["added"],
		"removed": plan["removed"],
		"params": _encoded(new_values),
		"dry_run": dry_run,
	}
	var notes: Array = []
	var fields: Variant = {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
	var params_changed: bool = not PropertyAccess.same_value(old_user, new_user)
	var added: Array = plan["added"]
	var removed: Array = plan["removed"]
	var changed: Array = result["changed"]
	var changes_anything: bool = params_changed or not changed.is_empty() or not added.is_empty() or not removed.is_empty()
	if not file.is_empty():
		result["file"] = file
	if dry_run != true and changes_anything:
		if file.is_empty():
			fields = _apply_in_scene(root, node, plan, new_build, new_user)
		else:
			var original: String = root.scene_file_path
			var left_at: int = int(Time.get_unix_time_from_system())
			var opened: Variant = await SceneAccess.target({"scene": file}, _log_buffer)
			if opened is Errors.McpError:
				fields = opened
			else:
				var opened_info: Dictionary = opened
				var effect_root: Node = opened_info["root"]
				# The effect scene as it is, which an instance may not show
				# (an override on an instance with editable children).
				var file_plan: Dictionary = diff(old_build, new_build, effect_root)
				result["changed"] = _changes_out(file_plan)
				result["conflicts"] = _conflicts_out(file_plan)
				var file_fields: Variant = _apply_in_scene(effect_root, effect_root, file_plan, new_build, new_user)
				if not file_fields is Errors.McpError:
					var saved: Variant = await save_effect_scene(file, left_at)
					if saved is Errors.McpError:
						file_fields = saved
					else:
						var file_info: Dictionary = file_fields
						file_info["scene"] = file
						file_info["unsaved"] = false
						file_info["saved"] = true
						notes.append("%s was changed and saved, so every instance of it changed. The change is one step in that scene's own history: undo it there (it stays open in a tab) and save." % file)
				var back: Variant = await SceneAccess.target({"scene": original}, _log_buffer)
				if back is Errors.McpError and not file_fields is Errors.McpError:
					file_fields = back
				fields = file_fields
	old_build.free()
	if is_instance_valid(new_build):
		new_build.free()
	if fields is Errors.McpError:
		return fields
	var conflicts: Array = result["conflicts"]
	if conflicts.size() > 0:
		notes.append("%d value(s) were changed by hand and kept; the new parameters would have changed them (see conflicts). Set them yourself, or reset them to the tool's value and call again." % conflicts.size())
	if not notes.is_empty():
		result["notes"] = notes
	return VisualSceneCommands.finish(result, fields, info["flags"])


## Saves the current edited scene (the effect scene). The editor updates
## the instances in another open scene when it switches back to it and sees
## a file the scene depends on modified after its last check; file times
## count whole seconds, so the save waits for the second after left_at
## (when the other scene was left). Returns null or an error.
static func save_effect_scene(file: String, left_at: int) -> Variant:
	var tree: SceneTree = Engine.get_main_loop() as SceneTree
	while int(Time.get_unix_time_from_system()) <= left_at:
		await tree.process_frame
	var saved: Variant = await SceneCommands.save_current(file)
	if saved is Errors.McpError:
		return saved
	return null


static func _changes_out(plan: Dictionary) -> Array:
	var out: Array = []
	for item: Dictionary in plan["changes"]:
		out.append({"node": item["node"], "property": item["property"], "old_value": _shown(item["live"]), "value": _shown(item["new"])})
	return out


static func _conflicts_out(plan: Dictionary) -> Array:
	var out: Array = []
	for item: Dictionary in plan["conflicts"]:
		out.append({"node": item["node"], "property": item["property"], "value": _shown(item["live"]), "tool_value": _shown(item["old"]), "wanted": _shown(item["new"])})
	return out


## Applies a plan to an effect in an open scene as one undo step. Returns
## the edit fields or an error.
static func _apply_in_scene(root: Node, effect: Node, plan: Dictionary, new_build: Node, new_user: Dictionary) -> Variant:
	var batch: VisualBatch = VisualBatch.new(root)
	batch.watch(effect)
	effect.set_meta(VfxBuilder.META_PARAMS, new_user)
	apply(plan, effect, new_build, batch)
	return batch.commit("Set VFX params of %s" % effect.name)


## A build of the recipe outside the scene, for comparing. Returns its root
## or an error.
static func _build_copy(recipe: Dictionary, values: Dictionary, user_params: Dictionary, files: Dictionary, renderer: String) -> Variant:
	var holder: Node = Node.new()
	var batch: VisualBatch = VisualBatch.new(holder)
	var controller: Script = files["controller"]
	var shaders: Dictionary = files["shaders"]
	var built: Variant = VfxBuilder.build(recipe, values, user_params, batch, controller, shaders, renderer)
	holder.free()
	if built is Errors.McpError:
		return built
	var info: Dictionary = built
	return info["root"]


# --- comparing builds ----------------------------------------------------------------


## The values of an effect tree: {key: value} where key is
## "<node path>|<property>" or "<node path>|<property>:<sub property>..."
## for values inside resources built into the effect, and
## "<node path>|@anim/<library>/<animation>:<property>" for animations.
## Object values that are resources built into the effect are visited; a
## resource saved in its own file counts as its path.
static func flatten(effect: Node) -> Dictionary:
	var out: Dictionary = {}
	var nodes: Array[Node] = [effect]
	nodes.append_array(effect.find_children("*", "", true, false))
	for node: Node in nodes:
		var node_key: String = "." if node == effect else str(effect.get_path_to(node))
		_flatten_object(node, node_key + "|", out, 0)
		if node is AnimationPlayer:
			var player: AnimationPlayer = node
			for library_name: StringName in player.get_animation_library_list():
				var library: AnimationLibrary = player.get_animation_library(library_name)
				for animation_name: StringName in library.get_animation_list():
					_flatten_object(library.get_animation(animation_name), "%s|@anim/%s/%s:" % [node_key, library_name, animation_name], out, 1)
	return out


static func _flatten_object(object: Object, prefix: String, out: Dictionary, depth: int) -> void:
	if depth > MAX_DEPTH:
		return
	for info: Dictionary in object.get_property_list():
		var usage: int = info["usage"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0:
			continue
		var name: String = info["name"]
		if SKIPPED.has(name) or name.begins_with("metadata/"):
			continue
		if object is AnimationPlayer and name.begins_with("libraries"):
			# Animations are compared track by track (see flatten).
			continue
		var value: Variant = object.get(name)
		if value is Resource:
			var resource: Resource = value
			var path: String = resource.resource_path
			if path.is_empty() or path.contains("::"):
				out[prefix + name] = "%s<%s>" % [MARK, resource.get_class()]
				_flatten_object(resource, prefix + name + ":", out, depth + 1)
			else:
				out[prefix + name] = MARK + path
		elif value is Object:
			continue
		else:
			out[prefix + name] = value


## The object and property a flatten() key names in an effect tree, or [].
static func resolve_key(effect: Node, key: String) -> Array:
	var bar: int = key.find("|")
	var node_key: String = key.substr(0, bar)
	var node: Node = effect if node_key == "." else effect.get_node_or_null(NodePath(node_key))
	if node == null:
		return []
	var parts: PackedStringArray = key.substr(bar + 1).split(":")
	var object: Object = node
	for i: int in parts.size() - 1:
		var part: String = parts[i]
		if part.begins_with("@anim/"):
			var names: PackedStringArray = part.trim_prefix("@anim/").split("/")
			var player: AnimationPlayer = node as AnimationPlayer
			if player == null or not player.has_animation_library(names[0]):
				return []
			var library: AnimationLibrary = player.get_animation_library(names[0])
			if not library.has_animation(names[1]):
				return []
			object = library.get_animation(names[1])
			continue
		var next: Variant = object.get(part)
		if not next is Object:
			return []
		object = next
	return [object, parts[parts.size() - 1]]


## What set_vfx_params changes in live to go from the old build to the new
## one: {"changes": [{"key", "node", "property", "live", "old", "new"}],
## "conflicts": [...], "added": [node paths], "removed": [node paths]}.
static func diff(old_build: Node, new_build: Node, live: Node) -> Dictionary:
	var before: Dictionary = flatten(old_build)
	var after: Dictionary = flatten(new_build)
	var now: Dictionary = flatten(live)
	var changes: Array = []
	var conflicts: Array = []
	var added: Array = []
	var removed: Array = []
	var old_nodes: Dictionary = _node_keys(before)
	var new_nodes: Dictionary = _node_keys(after)
	var live_nodes: Dictionary = _node_keys(now)
	for node_key: Variant in new_nodes:
		if not old_nodes.has(node_key) and not live_nodes.has(node_key) and not _parent_new(str(node_key), old_nodes):
			added.append(node_key)
	for node_key: Variant in old_nodes:
		if not new_nodes.has(node_key) and live_nodes.has(node_key) and not _parent_gone(str(node_key), new_nodes):
			removed.append(node_key)
	var keys: Dictionary = {}
	for key: Variant in before:
		keys[key] = true
	for key: Variant in after:
		keys[key] = true
	var sorted: Array = keys.keys()
	sorted.sort()
	var replaced_prefixes: Array = []
	for key_value: Variant in sorted:
		var key: String = key_value
		var node_key: String = key.substr(0, key.find("|"))
		if not new_nodes.has(node_key) or not old_nodes.has(node_key) or not live_nodes.has(node_key):
			continue
		if _under(key, replaced_prefixes):
			continue
		var old_value: Variant = before.get(key)
		var new_value: Variant = after.get(key)
		if PropertyAccess.same_value(old_value, new_value):
			continue
		var live_value: Variant = now.get(key)
		var entry: Dictionary = {
			"key": key,
			"node": node_key,
			"property": key.substr(key.find("|") + 1),
			"live": live_value,
			"old": old_value,
			"new": new_value,
		}
		if PropertyAccess.same_value(live_value, old_value):
			if _is_inline(new_value) or _is_inline(old_value):
				# A resource of another kind (or none): the new build's
				# resource replaces it whole.
				replaced_prefixes.append(key + ":")
			changes.append(entry)
		else:
			conflicts.append(entry)
	return {"changes": changes, "conflicts": conflicts, "added": added, "removed": removed}


static func _is_inline(value: Variant) -> bool:
	return value is String and str(value).begins_with(MARK + "<")


static func _is_file(value: Variant) -> bool:
	return value is String and str(value).begins_with(MARK) and not str(value).begins_with(MARK + "<")


## A flatten() value for a result: a resource is its class or path.
static func _shown(value: Variant) -> Variant:
	if value is String and str(value).begins_with(MARK):
		return str(value).trim_prefix(MARK)
	return VariantCodec.encode(value)


static func _under(key: String, prefixes: Array) -> bool:
	for prefix: Variant in prefixes:
		if key.begins_with(str(prefix)):
			return true
	return false


static func _node_keys(values: Dictionary) -> Dictionary:
	var out: Dictionary = {}
	for key: Variant in values:
		var text: String = key
		out[text.substr(0, text.find("|"))] = true
	return out


static func _parent_new(node_key: String, old_nodes: Dictionary) -> bool:
	var parent: String = node_key.get_base_dir()
	return not parent.is_empty() and not old_nodes.has(parent)


static func _parent_gone(node_key: String, new_nodes: Dictionary) -> bool:
	var parent: String = node_key.get_base_dir()
	return not parent.is_empty() and not new_nodes.has(parent)


## Applies a diff to live, recorded in batch for one undo step.
static func apply(plan: Dictionary, live: Node, new_build: Node, batch: VisualBatch) -> void:
	for item: Dictionary in plan["changes"]:
		var key: String = item["key"]
		var target: Array = resolve_key(live, key)
		if target.is_empty():
			continue
		var object: Object = target[0]
		var property: String = target[1]
		var value: Variant = item["new"]
		if _is_inline(value):
			var source: Array = resolve_key(new_build, key)
			value = null
			if not source.is_empty():
				var source_object: Object = source[0]
				value = source_object.get(str(source[1]))
			if value is Resource:
				var source_resource: Resource = value
				value = source_resource.duplicate(true)
		elif _is_file(value):
			value = ResourceLoader.load(str(value).trim_prefix(MARK))
		batch.watch(object)
		object.set(property, value)
	for node_key: Variant in plan["removed"]:
		var gone: Node = live.get_node_or_null(NodePath(str(node_key)))
		if gone == null:
			continue
		batch.remove_node(gone)
	for node_key: Variant in plan["added"]:
		var made: Node = new_build.get_node_or_null(NodePath(str(node_key)))
		if made == null:
			continue
		var parent_key: String = str(node_key).get_base_dir()
		var parent: Node = live if parent_key.is_empty() else live.get_node_or_null(NodePath(parent_key))
		if parent == null:
			continue
		made.get_parent().remove_child(made)
		batch.add_node(parent, made)
