@tool
extends RefCounted
## Rules shared by the node tools: which nodes of a scene an operation may
## touch, node and group names, and node class names.
##
## What Godot allows (read from the scene tree dock of Godot 4.7.2 and
## checked by the tests):
## - A node owned by the edited scene root is the scene's own node. It can be
##   deleted, moved, renamed and duplicated, except the root itself, which can
##   only be renamed.
## - A node inside an instanced sub-scene is owned by that instance, not by
##   the scene ("foreign"). Without editable children it is not part of the
##   scene at all and no tool can address it. With editable children on, its
##   properties can be overridden, children can be added under it, signals
##   connected and groups added, and it can be duplicated (the copy belongs to
##   the scene); deleting, moving and renaming it is refused, as the dock does
##   ("Can't operate on nodes from a foreign scene!").
## - In an inherited scene, the root and every node that comes from the base
##   scene are refused for delete and move, and those nodes (not the root) for
##   rename ("Can't operate on nodes the current scene inherits from!").

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")

const MAX_CLASS_SUGGESTIONS: int = 5
## Characters the editor does not allow in node names.
const INVALID_NAME_CHARACTERS: String = ". : @ / \" %"


# --- which nodes may be edited ---------------------------------------------


## The instance root that owns node when node comes from an instanced
## sub-scene (its owner is not the scene root), or null.
static func foreign_owner(root: Node, node: Node) -> Node:
	if node == root or node.owner == root:
		return null
	return node.owner


## True when node comes from the base scene of an inherited scene (the root
## of an inherited scene included).
static func is_inherited(root: Node, node: Node) -> bool:
	var base: SceneState = base_state(root)
	if base == null:
		return false
	if node == root:
		return true
	if node.owner != root:
		return false
	return state_has_node(base, SceneAccess.node_path(root, node), 0)


## The scene state of the scene root inherits from, or null.
static func base_state(root: Node) -> SceneState:
	if root == null or root.scene_file_path.is_empty() or not ResourceLoader.exists(root.scene_file_path):
		return null
	var packed: PackedScene = ResourceLoader.load(root.scene_file_path) as PackedScene
	if packed == null:
		return null
	return packed.get_state().get_base_scene_state()


## True when state (or a scene it inherits from) has a node at path.
static func state_has_node(state: SceneState, path: String, depth: int) -> bool:
	if state == null or depth > 32:
		return false
	for i: int in state.get_node_count():
		if SceneAccess.state_path(state.get_node_path(i)) == path:
			return true
	return state_has_node(state.get_base_scene_state(), path, depth + 1)


## Past participles of the actions check_structure_edit names.
const PAST_TENSE: Dictionary = {"delete": "deleted", "move": "moved", "rename": "renamed"}


## invalid_params when the node may not be deleted, moved or renamed (action
## names the operation in the message), or null. The root is the caller's
## business.
static func check_structure_edit(root: Node, node: Node, action: String) -> Errors.McpError:
	var done: String = str(PAST_TENSE.get(action, action + "d"))
	var instance: Node = foreign_owner(root, node)
	if instance != null:
		var instance_path: String = SceneAccess.node_path(root, instance)
		return Errors.invalid_params(
			"%s belongs to the instanced scene %s (instance root %s); Godot only allows overriding their properties, so they cannot be %s." % [
				SceneAccess.node_path(root, node), instance.scene_file_path, instance_path, done],
			"Open %s with open_scene and change it there, or %s the instance root %s itself." % [instance.scene_file_path, action, instance_path],
			{"path": SceneAccess.node_path(root, node), "instance_root": instance_path, "instance": instance.scene_file_path}
		)
	if node != root and is_inherited(root, node):
		var base_path: String = base_scene_path(root)
		return Errors.invalid_params(
			"%s comes from the scene %s that this scene inherits from; Godot only allows overriding the properties of inherited nodes, so they cannot be %s." % [
				SceneAccess.node_path(root, node), base_path, done],
			"Open %s with open_scene and change it there; inherited nodes can only have their properties overridden here." % base_path,
			{"path": SceneAccess.node_path(root, node), "inherited_from": base_path}
		)
	return null


## The res:// path of the scene root inherits from, or "".
static func base_scene_path(root: Node) -> String:
	if root.scene_file_path.is_empty() or not ResourceLoader.exists(root.scene_file_path):
		return ""
	var packed: PackedScene = ResourceLoader.load(root.scene_file_path) as PackedScene
	if packed == null:
		return ""
	var state: SceneState = packed.get_state()
	if state.get_node_count() == 0:
		return ""
	var instance: PackedScene = state.get_node_instance(0)
	return instance.resource_path if instance != null else ""


static func refuse_root(action: String) -> Errors.McpError:
	return Errors.invalid_params(
		"The scene root cannot be %s." % action,
		"Pass the path of a node below the root; the root itself can only be renamed."
	)


# --- names -----------------------------------------------------------------


## invalid_params when text is not a valid node name, or null. key names the
## parameter.
static func check_node_name(text: String, key: String = "name") -> Errors.McpError:
	if text.strip_edges().is_empty():
		return Errors.invalid_params("%s must not be empty." % key, "Pass a node name such as \"Player\".")
	if text.validate_node_name() != text:
		return Errors.invalid_params(
			"%s is not a valid node name: the characters %s are not allowed." % [text, INVALID_NAME_CHARACTERS],
			"For example %s." % text.validate_node_name(),
			{"name": text, "suggestion": text.validate_node_name()}
		)
	if text.strip_edges() != text:
		return Errors.invalid_params(
			"%s is not a valid node name: it starts or ends with whitespace." % JSON.stringify(text),
			"Use %s." % JSON.stringify(text.strip_edges()),
			{"name": text, "suggestion": text.strip_edges()}
		)
	return null


## The child of parent named name, other than except, or null.
static func sibling_named(parent: Node, name: String, except: Node = null) -> Node:
	var found: Node = parent.get_node_or_null(NodePath(name)) if not name.contains("/") else null
	if found != null and found.get_parent() == parent and found != except:
		return found
	return null


## The default name the editor gives a new node of the class: the class
## name, in the casing set by editor/naming/node_name_casing.
static func default_node_name(class_text: String) -> String:
	var casing_value: Variant = ProjectSettings.get_setting("editor/naming/node_name_casing", 0)
	var casing: int = casing_value if casing_value is int else 0
	match casing:
		1:
			return class_text.to_camel_case()
		2:
			return class_text.to_snake_case()
	return class_text


## invalid_params when a group name cannot be used, or null.
static func check_group_name(text: String, key: String = "group") -> Errors.McpError:
	if text.strip_edges().is_empty():
		return Errors.invalid_params("%s must not be empty." % key, "Pass a group name such as \"enemies\".")
	if text.strip_edges() != text:
		return Errors.invalid_params(
			"%s is not a valid group name: it starts or ends with whitespace." % JSON.stringify(text),
			"Use %s; the editor strips the whitespace too." % JSON.stringify(text.strip_edges())
		)
	if text.begins_with("_"):
		return Errors.invalid_params(
			"%s is not a valid group name: names starting with \"_\" are used by the engine for internal groups." % text,
			"Choose a name that does not start with \"_\"."
		)
	return null


# --- classes ---------------------------------------------------------------


## Resolves a class name that may be an engine class or a global script
## class (class_name) whose native base inherits base_class. Returns
## {"class": the name, "native": the engine class to instantiate, "script":
## Script or null} or invalid_params with close names in data.suggestions.
static func resolve_class(type: String, base_class: String, key: String = "type") -> Variant:
	var reason: String = ""
	if ClassDB.class_exists(type):
		if type != base_class and not ClassDB.is_parent_class(type, base_class):
			reason = "%s is not a %s class" % [type, base_class]
		elif not ClassDB.can_instantiate(type):
			reason = "%s is abstract and cannot be instanced" % type
		elif ClassDB.class_get_api_type(type) != ClassDB.API_CORE:
			reason = "%s is an editor class and does not exist in a running game" % type
		if reason.is_empty():
			return {"class": type, "native": type, "script": null}
	else:
		var entry: Dictionary = global_class(type)
		if entry.is_empty():
			reason = "there is no engine class or global script class (class_name) named %s" % type
		else:
			var script: Script = ResourceLoader.load(str(entry["path"])) as Script
			if script == null:
				reason = "the script %s of the class %s could not be loaded" % [entry["path"], type]
			else:
				var native: String = str(script.get_instance_base_type())
				if native != base_class and not ClassDB.is_parent_class(native, base_class):
					reason = "%s (%s) extends %s, which is not a %s class" % [type, entry["path"], native, base_class]
				# Script.can_instantiate() is false for every non-tool script in
				# the editor (scripting is off there), so it says nothing here.
				elif _is_abstract_script(script):
					reason = "the script class %s (%s) cannot be instanced" % [type, entry["path"]]
				elif not ClassDB.can_instantiate(native):
					reason = "%s extends the abstract class %s" % [type, native]
				if reason.is_empty():
					return {"class": type, "native": native, "script": script}
	var suggestions: Array = suggest_classes(type, base_class)
	var hint: String = "Use an engine class or a class_name script that extends %s." % base_class
	if not suggestions.is_empty():
		hint = "Did you mean %s?" % ", ".join(PackedStringArray(suggestions))
	return Errors.invalid_params(
		"%s must be an instantiable %s class: %s." % [key, base_class, reason],
		hint,
		{key: type, "suggestions": suggestions}
	)


static func _is_abstract_script(script: Script) -> bool:
	if script is GDScript:
		var gdscript: GDScript = script
		return gdscript.is_abstract()
	return false


## The global class entry ({"class", "base", "path", ...}) named type, or {}.
static func global_class(type: String) -> Dictionary:
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		if str(entry.get("class", "")) == type:
			return entry
	return {}


## True when the global class named type has base_class as a native ancestor.
static func global_class_inherits(type: String, base_class: String, depth: int = 0) -> bool:
	if depth > 32:
		return false
	if ClassDB.class_exists(type):
		return type == base_class or ClassDB.is_parent_class(type, base_class)
	var entry: Dictionary = global_class(type)
	if entry.is_empty():
		return false
	return global_class_inherits(str(entry.get("base", "")), base_class, depth + 1)


## Up to five instantiable classes inheriting base_class (engine classes and
## the project's global script classes) whose names look like text.
static func suggest_classes(text: String, base_class: String) -> Array:
	var wanted: String = text.to_lower()
	var candidates: PackedStringArray = PackedStringArray([base_class])
	for name: StringName in ClassDB.get_inheriters_from_class(base_class):
		var class_text: String = str(name)
		if ClassDB.can_instantiate(class_text) and ClassDB.class_get_api_type(class_text) == ClassDB.API_CORE:
			candidates.append(class_text)
	for entry: Dictionary in ProjectSettings.get_global_class_list():
		var global_name: String = str(entry.get("class", ""))
		if global_class_inherits(global_name, base_class):
			candidates.append(global_name)
	var scored: Array = []
	for candidate: String in candidates:
		var score: float = wanted.similarity(candidate.to_lower())
		if score > 0.0:
			scored.append([score, candidate])
	scored.sort_custom(func(a: Array, b: Array) -> bool:
		var sa: float = a[0]
		var sb: float = b[0]
		if sa != sb:
			return sa > sb
		var na: String = a[1]
		var nb: String = b[1]
		return na < nb)
	var out: Array = []
	for item: Array in scored:
		if out.size() >= MAX_CLASS_SUGGESTIONS:
			break
		if not out.has(item[1]):
			out.append(item[1])
	return out


## Creates an object of a class resolved by resolve_class(): the native class
## with the script attached.
static func instantiate(resolved: Dictionary) -> Object:
	var instance: Object = ClassDB.instantiate(str(resolved["native"]))
	var script: Variant = resolved["script"]
	if instance != null and script is Script:
		instance.set_script(script)
	return instance


## The class name reported for a node: its global script class when it has
## one, else its engine class.
static func script_class_name(object: Object) -> String:
	var attached: Variant = object.get_script()
	if attached is Script:
		var script: Script = attached
		var global_name: String = str(script.get_global_name())
		if not global_name.is_empty():
			return global_name
	return ""


## The res:// path of a Script held in a Variant, or "".
static func script_path_of(value: Variant) -> String:
	if value is Script:
		var script: Script = value
		return script.resource_path
	return ""


## Path of the script attached to object, or null.
static func script_path(object: Object) -> Variant:
	var attached: Variant = object.get_script()
	if attached is Script:
		var script: Script = attached
		if not script.resource_path.is_empty():
			return script.resource_path
	return null
