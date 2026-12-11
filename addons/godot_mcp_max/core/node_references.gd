@tool
extends RefCounted
## Keeps NodePath references pointing at the right nodes when nodes are
## renamed or moved, as the editor's scene tree dock does.
##
## Godot 4.7.2 (SceneTreeDock::perform_node_renames) fixes, in the same undo
## step as the rename or reparent:
## - every NodePath stored in a node property (also inside arrays,
##   dictionaries and built-in resources) of every node of the scene, when the
##   path points at a node that moves, or when the node holding it moves;
## - the track paths of the animations of every AnimationPlayer (and
##   AnimationMixer) whose tracks point at a node that moves, unless the
##   editor setting editors/animation/autorename_animation_tracks is off.
## Node.reparent() and Node.set_name() alone fix nothing. This file does the
## same with public APIs. References it cannot fix (inside external resource
## files, imported or read-only animations) are reported as stale.

const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")

const AUTORENAME_SETTING: String = "editors/animation/autorename_animation_tracks"
const MAX_DEPTH: int = 16
## PROPERTY_HINT_NO_NODEPATH (the hint after PROPERTY_HINT_ONESHOT in Godot
## 4.7): the property never holds a NodePath. Not exposed to GDScript.
const HINT_NO_NODEPATH: int = PROPERTY_HINT_ONESHOT + 1


## New absolute paths of node and its descendants after node is renamed to
## new_name under new_parent: {Node: NodePath}. new_parent may be node's
## current parent.
static func plan(node: Node, new_parent: Node, new_name: String) -> Dictionary:
	var renames: Dictionary = {}
	var base: String = str(new_parent.get_path())
	_fill(node, (base if base != "/" else "") + "/" + new_name, renames)
	return renames


static func _fill(node: Node, new_path: String, renames: Dictionary) -> void:
	renames[node] = NodePath(new_path)
	for child: Node in node.get_children():
		_fill(child, new_path + "/" + str(child.name), renames)


## The relative path from the node at absolute path from to the node at
## absolute path to ("." when they are the same), like the engine's
## NodePath::rel_path_to(), which GDScript does not expose. Subnames are
## ignored.
static func relative_path(from: NodePath, to: NodePath) -> String:
	var a: PackedStringArray = PackedStringArray()
	for i: int in from.get_name_count():
		a.append(str(from.get_name(i)))
	var b: PackedStringArray = PackedStringArray()
	for i: int in to.get_name_count():
		b.append(str(to.get_name(i)))
	var common: int = 0
	while common < a.size() and common < b.size() and a[common] == b[common]:
		common += 1
	var parts: PackedStringArray = PackedStringArray()
	for i: int in range(common, a.size()):
		parts.append("..")
	for i: int in range(common, b.size()):
		parts.append(b[i])
	return "." if parts.is_empty() else "/".join(parts)


## Adds the do and undo operations that fix every reference to the nodes in
## renames to step's action. Must be called after the operations that move or
## rename the nodes. Returns {"updated": [{"node", "property"}], "stale":
## [{"node", "property", "reason"}]} with node paths as they are after the
## edit.
static func record(manager: EditorUndoRedoManager, root: Node, renames: Dictionary) -> Dictionary:
	var updated: Array = []
	var stale: Array = []
	var autorename: bool = true
	var settings: EditorSettings = EditorInterface.get_editor_settings()
	if settings != null and settings.has_setting(AUTORENAME_SETTING):
		var setting: Variant = settings.get_setting(AUTORENAME_SETTING)
		autorename = setting if setting is bool else true
	var seen_animations: Dictionary = {}
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		var label: String = _new_label(root, node, renames)
		if autorename and node is AnimationMixer:
			_fix_animations(manager, root, node as AnimationMixer, renames, seen_animations, label, updated, stale)
		_fix_object(manager, node, node, renames, false, label, "", updated, stale, 0)
		var children: Array[Node] = node.get_children()
		children.reverse()
		stack.append_array(children)
	return {"updated": updated, "stale": stale}


## Path of node relative to root after the edit.
static func _new_label(root: Node, node: Node, renames: Dictionary) -> String:
	if not renames.has(node):
		return SceneAccess.node_path(root, node)
	var root_path: NodePath = renames[root] if renames.has(root) else root.get_path()
	var new_path: NodePath = renames[node]
	var text: String = relative_path(root_path, new_path)
	return "." if text.is_empty() or text == "." else text


static func _fix_object(manager: EditorUndoRedoManager, holder: Node, object: Object, renames: Dictionary, inside_resource: bool, label: String, prefix: String, updated: Array, stale: Array, depth: int) -> void:
	if depth > MAX_DEPTH:
		return
	for prop: Dictionary in object.get_property_list():
		var usage: int = prop["usage"]
		if (usage & (PROPERTY_USAGE_STORAGE | PROPERTY_USAGE_EDITOR)) == 0:
			continue
		var hint: int = prop["hint"]
		if hint == HINT_NO_NODEPATH:
			continue
		var type: int = prop["type"]
		if type != TYPE_OBJECT and type != TYPE_NODE_PATH and type != TYPE_ARRAY and type != TYPE_DICTIONARY:
			continue
		var name: String = str(prop["name"])
		var value: Variant = object.get(name)
		if value is Resource:
			var resource: Resource = value
			_fix_resource(manager, holder, resource, renames, label, prefix + name + ":", updated, stale, depth)
			continue
		var fixed: Array = [value]
		if _fix_value(holder, fixed, renames, inside_resource):
			manager.add_do_property(object, name, fixed[0])
			manager.add_undo_property(object, name, value)
			updated.append({"node": label, "property": prefix + name})


static func _fix_resource(manager: EditorUndoRedoManager, holder: Node, resource: Resource, renames: Dictionary, label: String, prefix: String, updated: Array, stale: Array, depth: int) -> void:
	if resource is Animation or resource is Material or resource is Script:
		return
	if _is_built_in(resource):
		_fix_object(manager, holder, resource, renames, true, label, prefix, updated, stale, depth + 1)
		return
	# External resource files are shared by other scenes; the editor leaves
	# them alone too. Report paths in them that point at a moved node.
	for prop: Dictionary in resource.get_property_list():
		var usage: int = prop["usage"]
		var prop_type: int = prop["type"]
		if (usage & PROPERTY_USAGE_STORAGE) == 0 or prop_type != TYPE_NODE_PATH:
			continue
		var path: NodePath = resource.get(str(prop["name"]))
		if path.is_empty():
			continue
		var target: Node = holder.get_node_or_null(path)
		if target != null and renames.has(target):
			stale.append({"node": label, "property": prefix + str(prop["name"]), "reason": "inside the resource file %s" % resource.resource_path})


static func _is_built_in(resource: Resource) -> bool:
	var path: String = resource.resource_path
	return path.is_empty() or path.contains("::")


## Fixes the NodePaths in box[0] (a NodePath, Array or Dictionary) seen from
## holder. Returns true and stores a fixed copy in box[0] when something
## changed.
static func _fix_value(holder: Node, box: Array, renames: Dictionary, inside_resource: bool) -> bool:
	var value: Variant = box[0]
	match typeof(value):
		TYPE_NODE_PATH:
			var path: NodePath = value
			if path.is_empty():
				return false
			if inside_resource and not holder.has_node(path):
				return false
			var fixed: Variant = _fixed_path(holder, path, renames)
			if fixed is NodePath and fixed != path:
				box[0] = fixed
				return true
		TYPE_ARRAY:
			var arr: Array = value
			var copy: Array = []
			var changed: bool = false
			for i: int in arr.size():
				var item: Array = [arr[i]]
				if _fix_value(holder, item, renames, inside_resource):
					if not changed:
						copy = arr.duplicate()
						changed = true
					copy[i] = item[0]
			if changed:
				box[0] = copy
				return true
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			var copy_dict: Dictionary = {}
			var changed_dict: bool = false
			for key: Variant in dict:
				var item: Array = [dict[key]]
				if _fix_value(holder, item, renames, inside_resource):
					if not changed_dict:
						copy_dict = dict.duplicate()
						changed_dict = true
					copy_dict[key] = item[0]
			if changed_dict:
				box[0] = copy_dict
				return true
	return false


## The new NodePath for path held by holder, or null when it needs no change.
static func _fixed_path(holder: Node, path: NodePath, renames: Dictionary) -> Variant:
	var target: Node = holder.get_node_or_null(path)
	if target == null:
		return null
	var subnames: String = ""
	if path.get_subname_count() > 0:
		subnames = ":" + str(path.get_concatenated_subnames())
	var holder_new: NodePath = renames[holder] if renames.has(holder) else holder.get_path()
	var target_new: NodePath = renames[target] if renames.has(target) else target.get_path()
	if not renames.has(holder) and not renames.has(target):
		return null
	var rel: String = relative_path(holder_new, target_new)
	if rel.is_empty():
		rel = "."
	return NodePath(rel + subnames)


static func _fix_animations(manager: EditorUndoRedoManager, root: Node, mixer: AnimationMixer, renames: Dictionary, seen: Dictionary, label: String, updated: Array, stale: Array) -> void:
	if mixer is AnimationTree:
		var tree: AnimationTree = mixer
		if tree.get_node_or_null(tree.anim_player) is AnimationPlayer:
			return
	var anim_root: Node = mixer.get_node_or_null(mixer.root_node)
	if anim_root == null:
		return
	var root_new: NodePath = renames[anim_root] if renames.has(anim_root) else anim_root.get_path()
	for anim_name: StringName in mixer.get_animation_list():
		var anim: Animation = mixer.get_animation(anim_name)
		if anim == null or seen.has(anim):
			continue
		seen[anim] = true
		var read_only: String = _animation_read_only(root, anim)
		for i: int in anim.get_track_count():
			var track_path: NodePath = anim.track_get_path(i)
			var target: Node = anim_root.get_node_or_null(track_path)
			if target == null or not renames.has(target):
				continue
			var property_label: String = "animation %s, track %d" % [str(anim_name), i]
			if anim.track_is_imported(i) or not read_only.is_empty():
				stale.append({"node": label, "property": property_label, "reason": read_only if not read_only.is_empty() else "the track is imported"})
				continue
			var target_new: NodePath = renames[target]
			var new_text: String = relative_path(root_new, target_new)
			if track_path.get_subname_count() > 0:
				new_text += ":" + str(track_path.get_concatenated_subnames())
			var new_path: NodePath = NodePath(new_text)
			if new_path == track_path:
				continue
			manager.add_do_method(anim, "track_set_path", i, new_path)
			manager.add_undo_method(anim, "track_set_path", i, track_path)
			updated.append({"node": label, "property": property_label})


## Why an animation cannot be changed from this scene ("" when it can): it
## is part of another scene file or of an imported file.
static func _animation_read_only(root: Node, anim: Animation) -> String:
	var path: String = anim.resource_path
	if path.is_empty():
		return ""
	var file: String = path.get_slice("::", 0)
	if path.contains("::"):
		if file == root.scene_file_path:
			return ""
		return "the animation is part of %s" % file
	if FileAccess.file_exists(path + ".import") or not ["tres", "res"].has(path.get_extension().to_lower()):
		return "the animation is imported from %s" % path
	return ""


# --- finding references --------------------------------------------------------------


## The references to the nodes in targets ({Node: true}) held in the scene
## of root, found where record() fixes them: NodePaths in node properties
## (also in arrays, dictionaries and built-in resources), NodePaths in
## external resource files (reported, never fixed) and animation track
## paths. Returns [{"kind", "from", "property", "target"}] with kind
## "node_path_property", "remote_transform" (RemoteTransform2D/3D
## remote_path), "tree_parameter" (an AnimationMixer's root_node,
## anim_player or advance_expression_base_node) or "animation_track".
static func find(root: Node, targets: Dictionary) -> Array:
	var out: Array = []
	var seen_animations: Dictionary = {}
	var stack: Array[Node] = [root]
	while not stack.is_empty():
		var node: Node = stack.pop_back()
		var label: String = SceneAccess.node_path(root, node)
		if node is AnimationMixer:
			_find_animations(root, node as AnimationMixer, targets, seen_animations, label, out)
		_find_object(root, node, node, targets, label, "", out, 0)
		var children: Array[Node] = node.get_children()
		children.reverse()
		for child: Node in children:
			if SceneAccess.belongs_to_scene(root, child):
				stack.append(child)
	return out


static func _find_object(root: Node, holder: Node, object: Object, targets: Dictionary, label: String, prefix: String, out: Array, depth: int) -> void:
	if depth > MAX_DEPTH:
		return
	for prop: Dictionary in object.get_property_list():
		var usage: int = prop["usage"]
		if (usage & (PROPERTY_USAGE_STORAGE | PROPERTY_USAGE_EDITOR)) == 0:
			continue
		var hint: int = prop["hint"]
		if hint == HINT_NO_NODEPATH:
			continue
		var type: int = prop["type"]
		if type != TYPE_OBJECT and type != TYPE_NODE_PATH and type != TYPE_ARRAY and type != TYPE_DICTIONARY:
			continue
		var name: String = str(prop["name"])
		var value: Variant = object.get(name)
		if value is Resource:
			var resource: Resource = value
			if resource is Animation or resource is Material or resource is Script:
				continue
			if _is_built_in(resource):
				_find_object(root, holder, resource, targets, label, prefix + name + ":", out, depth + 1)
			else:
				for res_prop: Dictionary in resource.get_property_list():
					var res_usage: int = res_prop["usage"]
					var res_type: int = res_prop["type"]
					if (res_usage & PROPERTY_USAGE_STORAGE) == 0 or res_type != TYPE_NODE_PATH:
						continue
					var res_path: NodePath = resource.get(str(res_prop["name"]))
					var res_target: Node = _target_in(holder, res_path, targets)
					if res_target != null:
						out.append({"kind": "node_path_property", "from": label, "property": "%s%s:%s" % [prefix, name, str(res_prop["name"])], "target": SceneAccess.node_path(root, res_target), "in_file": resource.resource_path})
			continue
		var found: Array = []
		_find_value(holder, value, targets, found)
		for target: Node in found:
			var kind: String = "node_path_property"
			if prefix.is_empty() and (object is RemoteTransform2D or object is RemoteTransform3D) and name == "remote_path":
				kind = "remote_transform"
			elif prefix.is_empty() and object is AnimationMixer and name in ["root_node", "anim_player", "advance_expression_base_node"]:
				kind = "tree_parameter"
			out.append({"kind": kind, "from": label, "property": prefix + name, "target": SceneAccess.node_path(root, target)})


static func _find_value(holder: Node, value: Variant, targets: Dictionary, found: Array) -> void:
	match typeof(value):
		TYPE_NODE_PATH:
			var held: NodePath = value
			var target: Node = _target_in(holder, held, targets)
			if target != null and not found.has(target):
				found.append(target)
		TYPE_ARRAY:
			var arr: Array = value
			for item: Variant in arr:
				_find_value(holder, item, targets, found)
		TYPE_DICTIONARY:
			var dict: Dictionary = value
			for key: Variant in dict:
				_find_value(holder, dict[key], targets, found)


## The node of targets a path held by holder points at, or null.
static func _target_in(holder: Node, path: NodePath, targets: Dictionary) -> Node:
	if path.is_empty():
		return null
	var target: Node = holder.get_node_or_null(NodePath(str(path).get_slice(":", 0)))
	if target != null and targets.has(target):
		return target
	return null


static func _find_animations(root: Node, mixer: AnimationMixer, targets: Dictionary, seen: Dictionary, label: String, out: Array) -> void:
	var anim_root: Node = mixer.get_node_or_null(mixer.root_node)
	if anim_root == null:
		return
	for anim_name: StringName in mixer.get_animation_list():
		var anim: Animation = mixer.get_animation(anim_name)
		if anim == null or seen.has(anim):
			continue
		seen[anim] = true
		for i: int in anim.get_track_count():
			var track_path: NodePath = anim.track_get_path(i)
			var target: Node = anim_root.get_node_or_null(NodePath(str(track_path).get_slice(":", 0)))
			if target != null and targets.has(target):
				out.append({"kind": "animation_track", "from": label, "property": "animation %s, track %d (%s)" % [str(anim_name), i, str(track_path)], "target": SceneAccess.node_path(root, target)})
