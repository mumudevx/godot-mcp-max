@tool
extends RefCounted
## The edits of one visual tool call (3D helpers, particles), recorded as one
## undo step.
##
## The visual tools are shortcuts over the node and resource tools, so they
## set properties the same way: every value goes through the value parser
## with the property's own type and hint, through the planners of
## update_property (NodePropertyCommands.plan_property) for objects that are
## already in the scene and of create_resource (ResourceCommands._plan) for
## resources the call makes. A batch collects:
## - plans on live objects (nodes of the scene and the resources built into
##   it), applied at once (so later values of the same call see them: a
##   property that only shows for an emission shape is accepted after the
##   shape is set) and recorded as do/undo properties at commit; discard()
##   puts them back;
## - values on new objects (nodes and resources the call creates), applied
##   at once, before the objects enter the scene;
## - nodes to add and nodes to remove.
## commit() records everything as one step of the scene's history. A batch in
## file mode (begin_file()) edits a resource saved in its own file instead:
## the step goes to the editor's global history and saves the file both ways,
## as edit_resource and set_shader_param do.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const Undo := preload("res://addons/godot_mcp_max/core/undo.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const ResourceFiles := preload("res://addons/godot_mcp_max/core/resource_files.gd")
const NodePropertyCommands := preload("res://addons/godot_mcp_max/commands/node_property_commands.gd")
const ResourceCommands := preload("res://addons/godot_mcp_max/commands/resource_commands.gd")
const PropertyAccess := preload("res://addons/godot_mcp_max/core/property_access.gd")

var root: Node = null
## Property plans with "label" (the path reported in changes) and "live"
## (recorded in the undo step) added.
var plans: Array[Dictionary] = []
## [parent, node] pairs to add.
var added: Array[Array] = []
## Nodes to remove.
var removed: Array[Node] = []
## Stored property values of each live object before the call first changed
## it: {instance id: [object, {property: value}]}. Setting one property can
## change others (a CPUParticles3D minimum above its maximum raises the
## maximum); commit() records those too, so undo restores the object
## exactly.
var snapshots: Dictionary = {}
## File mode: the file and the resource that is saved to it.
var file: String = ""
var file_resource: Resource = null


func _init(p_root: Node) -> void:
	root = p_root


## Switches the batch to editing resources of file (saving save_target).
func begin_file(p_file: String, save_target: Resource) -> void:
	file = p_file
	file_resource = save_target


## Plans a property of a live node (path may continue into resources built
## into the scene, as update_property allows). label is the path reported in
## changes. Returns null or an error.
func set_live(node: Node, path: String, raw: Variant, label: String, value_label: String = "") -> Errors.McpError:
	var planned: Variant = NodePropertyCommands.plan_property(root, node, path, raw, value_label if not value_label.is_empty() else label)
	if planned is Errors.McpError:
		return planned
	_apply_live(planned, label)
	return null


## Sets a property of a live object (a node of the scene or a resource built
## into it) to an object the caller made or found, such as a shared texture,
## and records it like set_live.
func assign(object: Object, property: String, value: Object, label: String) -> void:
	var old: Variant = object.get(property)
	var unchanged: bool = PropertyAccess.same_value(old, value)
	if not unchanged:
		_snapshot(object)
		object.set(property, value)
	plans.append({
		"object": object, "property": property, "sub": "", "indexed": property, "property_path": property,
		"old": old, "old_whole": old, "new": value, "unchanged": unchanged, "label": label, "live": true,
	})


## Records the stored values of a live object that the caller is about to
## change directly (an engine call such as a navigation bake, or a list
## such as polygon outlines that the value parser does not take). commit()
## records every stored property that changed; discard() puts them back.
func watch(object: Object) -> void:
	_snapshot(object)


## Plans a property of a resource saved in the batch's file (file mode).
func set_in_file(resource: Resource, path: String, raw: Variant, label: String, value_label: String = "") -> Errors.McpError:
	var planned: Variant = ResourceCommands._plan(resource, file, path, raw, value_label if not value_label.is_empty() else label)
	if planned is Errors.McpError:
		return planned
	_apply_live(planned, label)
	return null


func _apply_live(planned: Variant, label: String) -> void:
	var plan: Dictionary = planned
	plan["label"] = label
	plan["live"] = true
	plans.append(plan)
	if not plan["unchanged"]:
		var object: Object = plan["object"]
		_snapshot(object)
		ResourceCommands._apply(plan)


## Records the stored property values of a live object before its first
## change in this batch.
func _snapshot(object: Object) -> void:
	var id: int = object.get_instance_id()
	if snapshots.has(id):
		return
	var values: Dictionary = {}
	for info: Dictionary in object.get_property_list():
		var usage: int = info["usage"]
		if (usage & PROPERTY_USAGE_STORAGE) != 0:
			var name: String = info["name"]
			values[name] = object.get(name)
	snapshots[id] = [object, values]


func _stored(plan: Dictionary) -> bool:
	var object: Object = plan["object"]
	var entry: Array = snapshots.get(object.get_instance_id(), [])
	if entry.is_empty():
		return false
	var values: Dictionary = entry[1]
	return values.has(str(plan["property"]))


## [[object, property, before, now]] for every stored property of the
## snapshotted objects that differs from its value before the call.
func _differences() -> Array:
	var out: Array = []
	for id: Variant in snapshots:
		var entry: Array = snapshots[id]
		var object: Object = entry[0]
		var values: Dictionary = entry[1]
		for name: Variant in values:
			var now: Variant = object.get(str(name))
			if not PropertyAccess.same_value(values[name], now):
				out.append([object, str(name), values[name], now])
	return out


## Sets a property of a new object (a node not yet in the scene, or a
## resource the call created) at once. Returns null or an error.
func set_new(object: Object, path: String, raw: Variant, label: String, value_label: String = "") -> Errors.McpError:
	var planned: Variant = null
	if object is Node:
		var node: Node = object
		planned = NodePropertyCommands.plan_property(root, node, path, raw, value_label if not value_label.is_empty() else label)
	else:
		var resource: Resource = object
		planned = ResourceCommands._plan(resource, "", path, raw, value_label if not value_label.is_empty() else label)
	if planned is Errors.McpError:
		return planned
	var plan: Dictionary = planned
	plan["label"] = label
	plan["live"] = false
	ResourceCommands._apply(plan)
	plans.append(plan)
	return null


## Plans a property on an object that may be live or new.
func set_value(object: Object, live: bool, path: String, raw: Variant, label: String, value_label: String = "") -> Errors.McpError:
	if not live:
		return set_new(object, path, raw, label, value_label)
	if not file.is_empty() and object is Resource:
		var resource: Resource = object
		return set_in_file(resource, path, raw, label, value_label)
	var node: Node = object
	return set_live(node, path, raw, label, value_label)


## Records adding node (with the children the call made) under parent.
func add_node(parent: Node, node: Node) -> void:
	added.append([parent, node])


## Records removing a node of the scene (with its subtree).
func remove_node(node: Node) -> void:
	removed.append(node)


## True when the batch would change something.
func has_changes() -> bool:
	if not added.is_empty() or not removed.is_empty():
		return true
	for plan: Dictionary in plans:
		if plan["live"] and not plan["unchanged"]:
			return true
	return not _differences().is_empty()


## The changes entries: [{"property", "old_value", "value", "unchanged"?}] in
## plan order. Read after commit() for live plans.
func changes() -> Array:
	var out: Array = []
	for plan: Dictionary in plans:
		var object: Object = plan["object"]
		var now: Variant = object.get_indexed(NodePath(str(plan["indexed"])))
		var entry: Dictionary = {
			"property": plan["label"],
			"old_value": VariantCodec.encode(plan["old"]) if plan["live"] else null,
			"value": VariantCodec.encode(now),
		}
		if plan["live"] and plan["unchanged"]:
			entry["unchanged"] = true
		out.append(entry)
	return out


## Records the batch as one undo step named action and runs it. Returns the
## edit fields: {"scene", "unsaved", "undo_action"} (undo_action null when
## nothing changed), or in file mode {"resource", "saved", "undo_action"};
## an error when the file could not be saved.
func commit(action: String) -> Variant:
	if not file.is_empty():
		return _commit_file(action)
	if not has_changes():
		return {"scene": SceneAccess.path_or_null(root), "unsaved": SceneAccess.is_unsaved(root), "undo_action": null}
	var step: Undo.Step = Undo.begin(action, root)
	_record(step.manager)
	return step.commit()


func _commit_file(action: String) -> Variant:
	if not has_changes():
		return {"resource": file, "saved": false, "undo_action": null}
	var manager: EditorUndoRedoManager = EditorInterface.get_editor_undo_redo()
	var saver: ResourceFiles.Saver = ResourceFiles.Saver.new()
	manager.create_action(action, UndoRedo.MERGE_DISABLE, file_resource)
	_record(manager)
	manager.add_do_method(saver, "save", file_resource, file)
	manager.add_undo_method(saver, "save", file_resource, file)
	manager.commit_action()
	if saver.last_error != OK:
		return Errors.internal(
			"The change was made in the editor but %s could not be saved: %s." % [file, error_string(saver.last_error)],
			"Check that the file is writable; the change is on the undo history.",
			{"resource": file, "undo_action": action}
		)
	return {"resource": file, "saved": true, "undo_action": action}


func _record(manager: EditorUndoRedoManager) -> void:
	for node: Node in removed:
		var parent: Node = node.get_parent()
		var owned: Array[Node] = []
		_collect_owned(node, root, owned)
		manager.add_do_method(parent, "remove_child", node)
		manager.add_undo_method(parent, "add_child", node, true)
		manager.add_undo_method(parent, "move_child", node, node.get_index())
		for owned_node: Node in owned:
			manager.add_undo_method(owned_node, "set_owner", root)
		manager.add_undo_reference(node)
	# Do: the planned values in order, then the stored values they changed
	# on the side (so redo ends where the call ended). Undo: every stored
	# property that changed goes back to its value before the call, which
	# also undoes those side effects and values set twice.
	var differences: Array = _differences()
	for plan: Dictionary in plans:
		if plan["live"] and not plan["unchanged"]:
			var object: Object = plan["object"]
			if str(plan["sub"]).is_empty():
				manager.add_do_property(object, str(plan["property"]), plan["new"])
			else:
				manager.add_do_method(object, "set_indexed", NodePath(str(plan["indexed"])), plan["new"])
	for difference: Array in differences:
		var changed_object: Object = difference[0]
		manager.add_do_property(changed_object, str(difference[1]), difference[3])
	for plan: Dictionary in plans:
		if plan["live"] and not plan["unchanged"] and not _stored(plan):
			# A property that is not stored is not in the snapshot.
			var unstored: Object = plan["object"]
			manager.add_undo_property(unstored, str(plan["property"]), plan["old_whole"])
	for difference: Array in differences:
		var changed_object: Object = difference[0]
		manager.add_undo_property(changed_object, str(difference[1]), difference[2])
	for pair: Array in added:
		var parent: Node = pair[0]
		var node: Node = pair[1]
		manager.add_do_method(parent, "add_child", node, true)
		var made: Array[Node] = []
		_collect_all(node, made)
		for made_node: Node in made:
			manager.add_do_method(made_node, "set_owner", root)
		manager.add_do_reference(node)
		manager.add_undo_method(parent, "remove_child", node)


static func _collect_owned(node: Node, owner: Node, out: Array[Node]) -> void:
	if node.owner == owner:
		out.append(node)
	for child: Node in node.get_children():
		_collect_owned(child, owner, out)


static func _collect_all(node: Node, out: Array[Node]) -> void:
	out.append(node)
	# The nodes inside an instanced scene belong to the instance, not to the
	# edited scene: only the instance root gets the scene as owner.
	if not node.scene_file_path.is_empty():
		return
	for child: Node in node.get_children():
		_collect_all(child, out)


# --- shared helpers --------------------------------------------------------------


## Undoes what a batch that failed before commit did: puts the values of
## live objects back and frees the new nodes.
func discard() -> void:
	for i: int in range(plans.size() - 1, -1, -1):
		var plan: Dictionary = plans[i]
		if plan["live"] and not plan["unchanged"] and not _stored(plan):
			var object: Object = plan["object"]
			object.set(str(plan["property"]), plan["old_whole"])
	for difference: Array in _differences():
		var changed_object: Object = difference[0]
		changed_object.set(str(difference[1]), difference[2])
	plans.clear()
	snapshots.clear()
	for pair: Array in added:
		var node: Node = pair[1]
		if is_instance_valid(node) and not node.is_inside_tree():
			node.free()
	added.clear()


## A unique child name under parent: name, or name2, name3, ... like the
## editor makes them.
static func unique_name(parent: Node, name: String) -> String:
	if parent.get_node_or_null(NodePath(name)) == null:
		return name
	var base: String = name
	var number: int = 2
	var digits: int = name.length()
	while digits > 0 and name[digits - 1].is_valid_int():
		digits -= 1
	if digits < name.length():
		base = name.substr(0, digits)
		number = name.substr(digits).to_int() + 1
	while parent.get_node_or_null(NodePath("%s%d" % [base, number])) != null:
		number += 1
	return "%s%d" % [base, number]
