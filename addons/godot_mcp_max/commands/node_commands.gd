@tool
extends RefCounted
## Node structure tools: add_node, delete_node, duplicate_node, move_node,
## rename_node.
##
## Every edit is one undo step in the history of the edited scene, recorded
## the way Godot 4.7.2's scene tree dock records the same action (see
## core/node_rules.gd for what may be edited and core/node_references.gd for
## NodePath fixing):
## - delete removes the node from its parent and keeps it alive in the undo
##   history; undo puts it back at its index and gives every node of the
##   subtree that the scene owned its owner back. Groups, outgoing signal
##   connections and editable-children flags stay on the nodes while they
##   are out of the tree, so undo restores them as they were. Saved
##   connections from the rest of the scene into the subtree are
##   disconnected by the same step (otherwise saving the scene logs an error
##   for each) and connected again by undo.
## - duplicate copies the subtree as the dock's Duplicate does: instanced
##   sub-scenes are instanced again from their file (so only their overrides
##   are copied), scripts, groups and stored properties are copied, signal
##   connections between copied nodes are re-targeted to the copies and
##   connections to other nodes are copied as they are.
## - move and rename fix NodePath properties and animation tracks that point
##   at the moved nodes, in the same undo step.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const Paths := preload("res://addons/godot_mcp_max/core/paths.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const NodeReferences := preload("res://addons/godot_mcp_max/core/node_references.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

## Object.CONNECT_INHERITED (32 in Godot 4.7): set on connections that an
## instanced or inherited scene brings. Not exposed to GDScript.
const CONNECT_INHERITED_FLAG: int = 32
const SceneCommands := preload("res://addons/godot_mcp_max/commands/scene_commands.gd")

## Size the editor gives a new Control whose minimum size is smaller than
## this on an axis (SceneTreeDock::_post_do_create).
const NEW_CONTROL_SIZE: float = 40.0
const MAX_DUPLICATE_DEPTH: int = 128

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("add_node", add_node)
	router.register("delete_node", delete_node)
	router.register("duplicate_node", duplicate_node)
	router.register("move_node", move_node)
	router.register("rename_node", rename_node)


## Resolves the scene target and a node path parameter. Returns {"root",
## "node", "flags"} or an error.
func _target_node(params: Dictionary, key: String = "path") -> Variant:
	var path_param: Variant = Params.optional_string(params, key, "")
	if path_param is Errors.McpError:
		return path_param
	if params.get(key) == null:
		return Errors.invalid_params("%s is required: the path of a node relative to the scene root (\".\" for the root)." % key)
	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var info: Dictionary = target
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(path_param), key)
	if resolved is Errors.McpError:
		return resolved
	return {"root": root, "node": resolved, "flags": info["flags"]}


static func _finish(result: Dictionary, fields: Dictionary, flags: Variant) -> Dictionary:
	result.merge(fields)
	if flags is Dictionary:
		var flag_fields: Dictionary = flags
		result.merge(flag_fields)
	return result


## A parent node for messages: its path, or "The scene root (Name)".
static func _parent_label(root: Node, parent: Node) -> String:
	if parent == root:
		return "The scene root (%s)" % str(root.name)
	return SceneAccess.node_path(root, parent)


## The edit fields of a call that changed nothing.
static func _unchanged_fields(root: Node) -> Dictionary:
	return {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}


# --- add_node ----------------------------------------------------------------


## Returns {"path", "name", "type", "parent", "index", "script"?} plus the edit
## fields.
func add_node(params: Dictionary) -> Variant:
	var type_param: Variant = Params.required_string(params, "type")
	if type_param is Errors.McpError:
		return type_param
	var parent_param: Variant = Params.optional_string(params, "parent", ".")
	if parent_param is Errors.McpError:
		return parent_param
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var script_param: Variant = Params.optional_string(params, "script", "")
	if script_param is Errors.McpError:
		return script_param
	var properties_param: Variant = params.get("properties")
	if properties_param != null and not properties_param is Dictionary:
		return Errors.invalid_params("properties must be an object of property name to value.")
	var name_text: String = name_param
	if params.get("name") != null:
		var bad_name: Errors.McpError = NodeRules.check_node_name(name_text)
		if bad_name != null:
			return bad_name
	var resolved_class: Variant = NodeRules.resolve_class(str(type_param), "Node", "type")
	if resolved_class is Errors.McpError:
		return resolved_class
	var class_info: Dictionary = resolved_class
	var script: Script = null
	var script_text: String = script_param
	if not script_text.is_empty():
		if class_info["script"] != null:
			return Errors.invalid_params(
				"%s is a script class and already brings its script %s; pass either a class_name type or script, not both." % [type_param, NodeRules.script_path_of(class_info["script"])]
			)
		var loaded: Variant = load_script(script_text, str(class_info["native"]))
		if loaded is Errors.McpError:
			return loaded
		script = loaded

	var target: Variant = await SceneAccess.target(params, _log_buffer)
	if target is Errors.McpError:
		return target
	var target_info: Dictionary = target
	var root: Node = target_info["root"]
	var parent_result: Variant = SceneAccess.resolve(root, str(parent_param), "parent")
	if parent_result is Errors.McpError:
		return parent_result
	var parent: Node = parent_result
	var index: int = parent.get_child_count()
	if params.get("index") != null:
		var index_value: Variant = Params.optional_int(params, "index", index, 0, parent.get_child_count())
		if index_value is Errors.McpError:
			return index_value
		index = index_value

	var instance: Object = NodeRules.instantiate(class_info)
	if not instance is Node:
		if instance != null and not instance is RefCounted:
			instance.free()
		return Errors.internal("Could not create a %s." % type_param)
	var node: Node = instance
	if script != null:
		node.set_script(script)
	node.name = name_text if not name_text.is_empty() else NodeRules.default_node_name(str(class_info["class"]))
	var properties: Dictionary = properties_param if properties_param is Dictionary else {}
	if node is Control and not properties.has("size"):
		var control: Control = node
		var min_size: Vector2 = control.get_minimum_size()
		control.size = Vector2(
			NEW_CONTROL_SIZE if min_size.x < 4.0 else min_size.x,
			NEW_CONTROL_SIZE if min_size.y < 4.0 else min_size.y
		)
	var parsed: Variant = SceneCommands._parse_properties(node, properties)
	if parsed is Errors.McpError:
		node.free()
		return parsed
	var values: Dictionary = parsed
	for key: String in values:
		node.set(key, values[key])

	var step: Undo.Step = Undo.begin("Add node %s" % str(node.name), root)
	step.manager.add_do_method(parent, "add_child", node, true)
	if index != parent.get_child_count():
		step.manager.add_do_method(parent, "move_child", node, index)
	step.manager.add_do_method(node, "set_owner", root)
	step.manager.add_do_reference(node)
	step.manager.add_undo_method(parent, "remove_child", node)
	var fields: Dictionary = step.commit()

	var result: Dictionary = {
		"path": SceneAccess.node_path(root, node),
		"name": str(node.name),
		"type": node.get_class(),
		"parent": SceneAccess.node_path(root, parent),
		"index": node.get_index(),
	}
	var attached: Variant = NodeRules.script_path(node)
	if attached != null:
		result["script"] = attached
	return _finish(result, fields, target_info["flags"])


## Loads the script at path and checks that a node of class native can carry
## it. Returns the Script or an error.
static func load_script(path_text: String, native: String) -> Variant:
	var normalized: Variant = Paths.normalize(path_text)
	if normalized is Errors.McpError:
		return normalized
	var path: String = normalized
	if not Paths.file_exists(path):
		return Paths.not_found(path, "script")
	var script: Script = ResourceLoader.load(path) as Script
	if script == null:
		return Errors.invalid_params("%s is not a script." % path, "Pass the path of a .gd file (or another script resource).")
	var base: String = str(script.get_instance_base_type())
	if not base.is_empty() and native != base and not ClassDB.is_parent_class(native, base):
		return Errors.invalid_params(
			"The script %s extends %s, so it cannot be attached to a %s." % [path, base, native],
			"Use a node type that inherits %s, or a script that extends %s or one of its base classes." % [base, native],
			{"script": path, "script_base": base, "type": native}
		)
	return script


# --- delete_node -------------------------------------------------------------


## Returns {"path", "type", "descendants", "connections_removed"} plus the edit
## fields.
func delete_node(params: Dictionary) -> Variant:
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	if node == root:
		return NodeRules.refuse_root("deleted")
	var refused: Errors.McpError = NodeRules.check_structure_edit(root, node, "delete")
	if refused != null:
		return refused
	var path: String = SceneAccess.node_path(root, node)
	var parent: Node = node.get_parent()
	var descendants: int = SceneAccess.count_nodes(root, node) - 1
	var connections: int = saved_connections_touching(root, node).size()

	var owned: Array[Node] = []
	_collect_owned(node, root, owned)
	var step: Undo.Step = Undo.begin("Delete node %s" % path, root)
	# Saved connections from the rest of the scene into the subtree are
	# taken off too: the scene would otherwise try to save connections to a
	# node that is no longer in it (the engine logs an error for each).
	for incoming: Array in _incoming_connections(root, node):
		var source: Node = incoming[0]
		step.manager.add_do_method(source, "disconnect", incoming[1], incoming[2])
	step.manager.add_do_method(parent, "remove_child", node)
	step.manager.add_undo_method(parent, "add_child", node, true)
	step.manager.add_undo_method(parent, "move_child", node, node.get_index())
	for owned_node: Node in owned:
		step.manager.add_undo_method(owned_node, "set_owner", root)
	for incoming: Array in _incoming_connections(root, node):
		var source: Node = incoming[0]
		step.manager.add_undo_method(source, "connect", incoming[1], incoming[2], incoming[3])
	step.manager.add_undo_reference(node)
	_forget_selection(node)
	var fields: Dictionary = step.commit()
	return _finish(
		{"path": path, "type": node.get_class(), "descendants": descendants, "connections_removed": connections},
		fields,
		info["flags"]
	)


## Nodes of the subtree of node (node included) whose owner is owner.
static func _collect_owned(node: Node, owner: Node, out: Array[Node]) -> void:
	if node.owner == owner:
		out.append(node)
	for child: Node in node.get_children():
		_collect_owned(child, owner, out)


## The signal connections saved in the scene (persistent, not from an
## instanced or inherited scene) that start or end in the subtree of node:
## [{"source", "signal", "target", "method"}].
static func saved_connections_touching(root: Node, node: Node) -> Array:
	var out: Array = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		var inside: bool = current == node or node.is_ancestor_of(current)
		for sig: Dictionary in current.get_signal_list():
			for connection: Dictionary in current.get_signal_connection_list(str(sig["name"])):
				var flags: int = connection["flags"]
				if (flags & CONNECT_PERSIST) == 0 or (flags & CONNECT_INHERITED_FLAG) != 0:
					continue
				var callable: Callable = connection["callable"]
				var target: Object = callable.get_object()
				if not target is Node:
					continue
				var target_node: Node = target
				var target_inside: bool = target_node == node or node.is_ancestor_of(target_node)
				if not inside and not target_inside:
					continue
				if not SceneAccess.belongs_to_scene(root, current) or not SceneAccess.belongs_to_scene(root, target_node):
					continue
				out.append({
					"source": SceneAccess.node_path(root, current),
					"signal": str(sig["name"]),
					"target": SceneAccess.node_path(root, target_node),
					"method": str(callable.get_method()),
				})
		stack.append_array(current.get_children())
	return out


## Persistent connections from nodes outside the subtree of node to nodes
## inside it: [[source, signal, callable, flags]].
static func _incoming_connections(root: Node, node: Node) -> Array:
	var out: Array = []
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		if current == node:
			continue
		for sig: Dictionary in current.get_signal_list():
			var signal_name: String = str(sig["name"])
			for connection: Dictionary in current.get_signal_connection_list(signal_name):
				var flags: int = connection["flags"]
				if (flags & CONNECT_PERSIST) == 0:
					continue
				var callable: Callable = connection["callable"]
				var target: Object = callable.get_object()
				if target is Node:
					var target_node: Node = target
					if target_node == node or node.is_ancestor_of(target_node):
						out.append([current, signal_name, callable, flags])
		stack.append_array(current.get_children())
	return out


## Takes the subtree of node out of the editor selection and the Inspector,
## as the dock does when it deletes nodes. Not an undo step.
static func _forget_selection(node: Node) -> void:
	var selection: EditorSelection = EditorInterface.get_selection()
	for selected: Node in selection.get_selected_nodes():
		if selected == node or node.is_ancestor_of(selected):
			selection.remove_node(selected)
	var inspector: EditorInspector = EditorInterface.get_inspector()
	var edited: Object = inspector.get_edited_object() if inspector != null else null
	if edited is Node:
		var edited_node: Node = edited
		if edited_node == node or node.is_ancestor_of(edited_node):
			EditorInterface.inspect_object(null)


# --- duplicate_node ----------------------------------------------------------


## Returns {"path", "name", "source", "descendants"} plus the edit fields.
func duplicate_node(params: Dictionary) -> Variant:
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var parent_param: Variant = Params.optional_string(params, "parent", "")
	if parent_param is Errors.McpError:
		return parent_param
	var name_text: String = name_param
	if params.get("name") != null:
		var bad_name: Errors.McpError = NodeRules.check_node_name(name_text)
		if bad_name != null:
			return bad_name
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	if node == root:
		return NodeRules.refuse_root("duplicated")
	var parent: Node = node.get_parent()
	if params.get("parent") != null:
		var parent_result: Variant = SceneAccess.resolve(root, str(parent_param), "parent")
		if parent_result is Errors.McpError:
			return parent_result
		parent = parent_result
	var same_parent: bool = parent == node.get_parent()
	var index: int = node.get_index() + 1 if same_parent else parent.get_child_count()
	if params.get("index") != null:
		var index_value: Variant = Params.optional_int(params, "index", index, 0, parent.get_child_count())
		if index_value is Errors.McpError:
			return index_value
		index = index_value

	var duplimap: Dictionary = {}
	var copy: Node = copy_subtree(node, duplimap)
	if copy == null:
		return Errors.internal("Duplicating %s failed." % SceneAccess.node_path(root, node), "Read the editor log for the cause.")
	copy_connections(node, copy)
	if not name_text.is_empty():
		copy.name = name_text
	# Nodes the scene saves: the copies of the nodes that were owned by the
	# node, its owner or any owner above (the dock's rule).
	var owners: Array[Node] = []
	var walk: Node = node
	while walk != null:
		owners.append(walk)
		walk = walk.owner
	var to_own: Array[Node] = [copy]
	var editable: Array[Node] = []
	for source: Variant in duplimap:
		var source_node: Node = source
		var copied: Node = duplimap[source]
		if copied != copy and owners.has(source_node.owner):
			to_own.append(copied)
	_collect_editable(node, copy, root, editable)

	var step: Undo.Step = Undo.begin("Duplicate node %s" % SceneAccess.node_path(root, node), root)
	step.manager.add_do_method(parent, "add_child", copy, true)
	if index != parent.get_child_count():
		step.manager.add_do_method(parent, "move_child", copy, index)
	for owned: Node in to_own:
		step.manager.add_do_method(owned, "set_owner", root)
	for instance: Node in editable:
		step.manager.add_do_method(root, "set_editable_instance", instance, true)
	step.manager.add_do_reference(copy)
	step.manager.add_undo_method(parent, "remove_child", copy)
	var fields: Dictionary = step.commit()
	return _finish(
		{
			"path": SceneAccess.node_path(root, copy),
			"name": str(copy.name),
			"source": SceneAccess.node_path(root, node),
			"descendants": SceneAccess.count_nodes(root, copy) - 1,
		},
		fields,
		info["flags"]
	)


## Copies of the instances in the subtree of source that have editable
## children, found by their path relative to source.
static func _collect_editable(source: Node, copy: Node, root: Node, out: Array[Node]) -> void:
	var stack: Array[Node] = [source]
	while not stack.is_empty():
		var current: Node = stack.pop_back()
		if current != root and not current.scene_file_path.is_empty() and root.is_editable_instance(current):
			var copied: Node = copy.get_node_or_null(source.get_path_to(current))
			if copied != null:
				out.append(copied)
		stack.append_array(current.get_children())


## Copies node and its subtree the way the editor's Duplicate does
## (Node::duplicate_from_editor): an instanced sub-scene is instanced again
## from its file in edit state, so only the values it overrides are copied;
## other nodes are created from their class. Then scripts and stored
## properties are copied. duplimap receives source -> copy for every node
## created explicitly (not the nodes an instance brings).
static func copy_subtree(node: Node, duplimap: Dictionary) -> Node:
	var copy: Node = _copy_structure(node, duplimap, 0)
	if copy == null:
		return null
	_copy_scripts(node, copy)
	_copy_properties(node, node, copy)
	return copy


static func _copy_structure(node: Node, duplimap: Dictionary, depth: int) -> Node:
	if depth > MAX_DUPLICATE_DEPTH:
		return null
	var copy: Node = null
	var instantiated: bool = false
	if not node.scene_file_path.is_empty():
		var packed: PackedScene = ResourceLoader.load(node.scene_file_path) as PackedScene
		if packed == null:
			return null
		copy = packed.instantiate(PackedScene.GEN_EDIT_STATE_INSTANCE)
		if copy == null:
			return null
		copy.set_scene_instance_load_placeholder(node.get_scene_instance_load_placeholder())
		instantiated = true
	else:
		var created: Object = ClassDB.instantiate(node.get_class())
		if not created is Node:
			if created != null and not created is RefCounted:
				created.free()
			return null
		copy = created
	copy.name = node.name
	duplimap[node] = copy
	for group: StringName in node.get_groups():
		if not str(group).begins_with("_") and not copy.is_in_group(group):
			copy.add_to_group(group, true)

	var hidden_roots: Array[Node] = []
	if instantiated:
		# Nodes of the instance hierarchy are not copied one by one; nodes the
		# scene added somewhere inside it are, and are put back where they were.
		var instance_roots: Array[Node] = [node]
		var queue: Array[Node] = [node]
		var q: int = 0
		while q < queue.size():
			var current: Node = queue[q]
			q += 1
			for child: Node in current.get_children():
				if not instance_roots.has(child.owner):
					if child.get_parent() != node and child.owner != child.get_parent():
						hidden_roots.append(child)
					continue
				queue.append(child)
				if not child.scene_file_path.is_empty() and instance_roots.has(child.owner):
					instance_roots.append(child)

	var children: Array[Node] = node.get_children()
	for i: int in children.size():
		var child: Node = children[i]
		if instantiated and child.owner == node:
			continue
		var child_copy: Node = _copy_structure(child, duplimap, depth + 1)
		if child_copy == null:
			copy.free()
			return null
		copy.add_child(child_copy)
		if i < copy.get_child_count() - 1:
			copy.move_child(child_copy, i)
	for hidden: Node in hidden_roots:
		var hidden_parent: Node = copy.get_node_or_null(node.get_path_to(hidden.get_parent()))
		if hidden_parent == null:
			copy.free()
			return null
		var hidden_copy: Node = _copy_structure(hidden, duplimap, depth + 1)
		if hidden_copy == null:
			copy.free()
			return null
		hidden_parent.add_child(hidden_copy)
		var position: int = hidden.get_index()
		if position < hidden_parent.get_child_count() - 1:
			hidden_parent.move_child(hidden_copy, position)
	return copy


static func _copy_scripts(source: Node, copy: Node) -> void:
	var attached: Variant = source.get_script()
	if not is_same(copy.get_script(), attached):
		copy.set_script(attached)
	var source_children: Array[Node] = source.get_children()
	for i: int in source_children.size():
		if i >= copy.get_child_count():
			return
		_copy_scripts(source_children[i], copy.get_child(i))


## Copies stored properties from source to copy and their children, as
## Node::_duplicate_properties does: containers are copied deeply, resources
## are shared (or duplicated when the property asks for it), and node
## references into the copied subtree point at the copies.
static func _copy_properties(subtree: Node, source: Node, copy: Node) -> void:
	for prop: Dictionary in source.get_property_list():
		var usage: int = prop["usage"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0:
			continue
		var name: String = str(prop["name"])
		if name == "script":
			continue
		var value: Variant = source.get(name)
		if value is Array:
			var arr_value: Array = value
			value = arr_value.duplicate(true)
		elif value is Dictionary:
			var dict_value: Dictionary = value
			value = dict_value.duplicate(true)
		if (usage & PROPERTY_USAGE_ALWAYS_DUPLICATE) != 0 and value is Resource:
			var res_value: Resource = value
			copy.set(name, res_value.duplicate())
		elif value is Node:
			var referenced: Node = value
			if referenced == subtree or subtree.is_ancestor_of(referenced):
				copy.set(name, copy.get_node_or_null(source.get_path_to(referenced)))
			else:
				copy.set(name, referenced)
		elif value is Array and _is_object_array(value):
			var arr: Array = value
			for i: int in arr.size():
				if arr[i] is Node:
					var item: Node = arr[i]
					if item == subtree or subtree.is_ancestor_of(item):
						arr[i] = copy.get_node_or_null(source.get_path_to(item))
			copy.set(name, arr)
		else:
			copy.set(name, value)
	var source_children: Array[Node] = source.get_children()
	for i: int in source_children.size():
		if i >= copy.get_child_count():
			return
		_copy_properties(subtree, source_children[i], copy.get_child(i))


static func _is_object_array(value: Variant) -> bool:
	var arr: Array = value
	return arr.get_typed_builtin() == TYPE_OBJECT


## Copies the persistent signal connections of the subtree of source onto
## copy, as Node::_duplicate_signals does: a connection whose target is in
## the copied subtree goes to the target's copy, others keep their target.
static func copy_connections(source: Node, copy: Node) -> void:
	var stack: Array[Node] = [source]
	while not stack.is_empty():
		var current: Node = stack.pop_front()
		var copied: Node = copy.get_node_or_null(source.get_path_to(current))
		for sig: Dictionary in current.get_signal_list():
			var signal_name: String = str(sig["name"])
			for connection: Dictionary in current.get_signal_connection_list(signal_name):
				var flags: int = connection["flags"]
				if (flags & CONNECT_PERSIST) == 0:
					continue
				var callable: Callable = connection["callable"]
				var target: Object = callable.get_object()
				if not target is Node or copied == null:
					continue
				var target_node: Node = target
				var relative: NodePath = source.get_path_to(target_node)
				if relative.is_empty():
					continue
				var copy_target: Node = target_node
				if (target_node == source or source.is_ancestor_of(target_node)) and copy.has_node(relative):
					copy_target = copy.get_node(relative)
				var method: StringName = callable.get_method()
				if method == &"":
					continue
				var new_callable: Callable = Callable(copy_target, method)
				var unbinds: int = callable.get_unbound_arguments_count()
				if unbinds > 0:
					new_callable = new_callable.unbind(unbinds)
				var binds: Array = callable.get_bound_arguments()
				if not binds.is_empty():
					new_callable = new_callable.bindv(binds)
				if not copied.is_connected(signal_name, new_callable):
					copied.connect(signal_name, new_callable, flags)
		stack.append_array(current.get_children())


# --- move_node ---------------------------------------------------------------


## Returns {"path", "old_path", "parent", "index", "kept_global_transform",
## "updated_references", "stale_references"} plus the edit fields.
func move_node(params: Dictionary) -> Variant:
	var parent_param: Variant = Params.optional_string(params, "parent", "")
	if parent_param is Errors.McpError:
		return parent_param
	var keep_param: Variant = Params.optional_bool(params, "keep_global_transform", true)
	if keep_param is Errors.McpError:
		return keep_param
	if params.get("parent") == null and params.get("index") == null:
		return Errors.invalid_params(
			"Pass parent (the new parent node), index (the new position among the siblings), or both.",
			"For example {\"path\": \"World/Player\", \"parent\": \"UI\"} or {\"path\": \"World/Player\", \"index\": 0}."
		)
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	if node == root:
		return NodeRules.refuse_root("moved")
	var refused: Errors.McpError = NodeRules.check_structure_edit(root, node, "move")
	if refused != null:
		return refused
	var old_parent: Node = node.get_parent()
	var new_parent: Node = old_parent
	if params.get("parent") != null:
		var parent_result: Variant = SceneAccess.resolve(root, str(parent_param), "parent")
		if parent_result is Errors.McpError:
			return parent_result
		new_parent = parent_result
	var old_path: String = SceneAccess.node_path(root, node)
	if new_parent == node or node.is_ancestor_of(new_parent):
		return Errors.invalid_params(
			"%s cannot be moved into itself or one of its own descendants (%s)." % [old_path, SceneAccess.node_path(root, new_parent)],
			"Choose a parent outside the subtree of %s." % old_path
		)
	var same_parent: bool = new_parent == old_parent
	if not same_parent:
		var clash: Node = NodeRules.sibling_named(new_parent, str(node.name))
		if clash != null:
			return Errors.already_exists(
				"%s already has a child named %s." % [_parent_label(root, new_parent), str(node.name)],
				"Rename one of the two nodes first with rename_node.",
				{"path": SceneAccess.node_path(root, clash)}
			)
	var max_index: int = new_parent.get_child_count() - 1 if same_parent else new_parent.get_child_count()
	var index: int = max_index
	if params.get("index") != null:
		var index_value: Variant = Params.optional_int(params, "index", index, 0, max_index)
		if index_value is Errors.McpError:
			return index_value
		index = index_value
	var old_index: int = node.get_index()
	var keep: bool = keep_param
	var kept: bool = not same_parent and keep and (node is Node2D or node is Node3D or node is Control)
	if same_parent and index == old_index:
		var unchanged: Dictionary = {
			"path": old_path, "old_path": old_path, "parent": SceneAccess.node_path(root, new_parent),
			"index": old_index, "kept_global_transform": false, "unchanged": true,
			"updated_references": [], "stale_references": [],
		}
		return _finish(unchanged, _unchanged_fields(root), info["flags"])

	var owned: Array[Node] = []
	_collect_owned(node, root, owned)
	var step: Undo.Step = Undo.begin("Move node %s" % old_path, root)
	var manager: EditorUndoRedoManager = step.manager
	if not same_parent:
		manager.add_do_method(old_parent, "remove_child", node)
		manager.add_do_method(new_parent, "add_child", node, true)
	manager.add_do_method(new_parent, "move_child", node, index)
	if kept:
		if node is Node2D:
			manager.add_do_method(node, "set_global_transform", (node as Node2D).global_transform)
		elif node is Node3D:
			manager.add_do_method(node, "set_global_transform", (node as Node3D).global_transform)
		elif node is Control:
			manager.add_do_method(node, "set_global_position", (node as Control).global_position)
	for owned_node: Node in owned:
		manager.add_do_method(owned_node, "set_owner", root)
	var references: Dictionary = NodeReferences.record(manager, root, NodeReferences.plan(node, new_parent, str(node.name)))

	if not same_parent:
		manager.add_undo_method(new_parent, "remove_child", node)
		manager.add_undo_method(old_parent, "add_child", node, true)
	manager.add_undo_method(old_parent, "move_child", node, old_index)
	for owned_node: Node in owned:
		manager.add_undo_method(owned_node, "set_owner", root)
	_record_layout_undo(manager, node)
	var fields: Dictionary = step.commit()
	return _finish(
		{
			"path": SceneAccess.node_path(root, node),
			"old_path": old_path,
			"parent": SceneAccess.node_path(root, new_parent),
			"index": node.get_index(),
			"kept_global_transform": kept,
			"updated_references": references["updated"],
			"stale_references": references["stale"],
		},
		fields,
		info["flags"]
	)


## Undo operations that put a moved node's transform and layout back exactly
## (a Container parent rearranges its children, and a global transform kept
## across parents changes the local one).
static func _record_layout_undo(manager: EditorUndoRedoManager, node: Node) -> void:
	if node is Node2D:
		manager.add_undo_property(node, "transform", (node as Node2D).transform)
	elif node is Node3D:
		manager.add_undo_property(node, "transform", (node as Node3D).transform)
	elif node is Control:
		var control: Control = node
		for property: String in ["layout_mode", "anchors_preset", "anchor_left", "anchor_top", "anchor_right", "anchor_bottom",
				"offset_left", "offset_top", "offset_right", "offset_bottom", "grow_horizontal", "grow_vertical",
				"rotation", "scale", "pivot_offset", "size_flags_horizontal", "size_flags_vertical"]:
			manager.add_undo_property(control, property, control.get(property))


# --- rename_node -------------------------------------------------------------


## Returns {"path", "old_path", "name", "old_name", "updated_references",
## "stale_references"} plus the edit fields.
func rename_node(params: Dictionary) -> Variant:
	var name_param: Variant = Params.required_string(params, "name")
	if name_param is Errors.McpError:
		return name_param
	var new_name: String = name_param
	var bad_name: Errors.McpError = NodeRules.check_node_name(new_name)
	if bad_name != null:
		return bad_name
	var resolved: Variant = await _target_node(params)
	if resolved is Errors.McpError:
		return resolved
	var info: Dictionary = resolved
	var root: Node = info["root"]
	var node: Node = info["node"]
	if node != root:
		var refused: Errors.McpError = NodeRules.check_structure_edit(root, node, "rename")
		if refused != null:
			return refused
	var old_name: String = str(node.name)
	var old_path: String = SceneAccess.node_path(root, node)
	if new_name == old_name:
		var unchanged: Dictionary = {
			"path": old_path, "old_path": old_path, "name": new_name, "old_name": old_name,
			"unchanged": true, "updated_references": [], "stale_references": [],
		}
		return _finish(unchanged, _unchanged_fields(root), info["flags"])
	var parent: Node = node.get_parent()
	if node != root:
		var clash: Node = NodeRules.sibling_named(parent, new_name, node)
		if clash != null:
			return Errors.already_exists(
				"%s already has a child named %s." % [_parent_label(root, parent), new_name],
				"Choose another name; rename_node does not pick one for you.",
				{"path": SceneAccess.node_path(root, clash)}
			)
	if node.unique_name_in_owner and node.owner != null:
		var unique: Node = node.owner.get_node_or_null(NodePath("%" + new_name))
		if unique != null and unique != node:
			return Errors.already_exists(
				"%s is a unique-name node and another node already has the unique name %%%s." % [old_path, new_name],
				"Choose another name.",
				{"path": SceneAccess.node_path(root, unique)}
			)

	var step: Undo.Step = Undo.begin("Rename node %s to %s" % [old_path, new_name], root)
	var references: Dictionary = NodeReferences.record(step.manager, root, NodeReferences.plan(node, parent, new_name))
	step.manager.add_do_method(node, "set_name", new_name)
	step.manager.add_undo_method(node, "set_name", old_name)
	var fields: Dictionary = step.commit()
	return _finish(
		{
			"path": SceneAccess.node_path(root, node),
			"old_path": old_path,
			"name": str(node.name),
			"old_name": old_name,
			"updated_references": references["updated"],
			"stale_references": references["stale"],
		},
		fields,
		info["flags"]
	)
