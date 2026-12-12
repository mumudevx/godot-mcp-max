@tool
extends RefCounted
## setup_ik_modifier: adds an inverse kinematics or look-at modifier to a
## Skeleton3D, with its bones, target and pole, as one undo step.
##
## The classes, as Godot ships them (checked with ClassDB on 4.7.2; the
## versions that added them are from the engine's release notes):
## - two_bone: TwoBoneIK3D (4.6): root, middle and end bone, target, pole.
## - fabrik, ccdik, jacobian: FABRIK3D, CCDIK3D, JacobianIK3D (4.6),
##   iterative chain solvers: root and end bone, target.
## - spline: SplineIK3D (4.6): root and end bone along a Path3D (target).
## - look_at: LookAtModifier3D (4.4): one bone turned toward a target.
## - aim: AimModifier3D (4.5): one bone aimed at a target node.
## - skeleton_ik: SkeletonIK3D (deprecated since 4.6 in favour of the
##   classes above): root and tip bone, target node.
## The 4.6 solvers keep their bones in "settings" (setting_count chains,
## settings/<i>/root_bone_name, settings/<i>/end_bone_name,
## settings/<i>/target_node, ...); the tool fills setting 0. A type whose
## class this Godot lacks is refused with unsupported_version naming the
## version that has it and the types that exist here.

const Errors := preload("res://addons/godot_mcp_max/core/errors.gd")
const CommandRouter := preload("res://addons/godot_mcp_max/core/command_router.gd")
const Params := preload("res://addons/godot_mcp_max/core/params.gd")
const SceneAccess := preload("res://addons/godot_mcp_max/core/scene_access.gd")
const ValueParser := preload("res://addons/godot_mcp_max/core/value_parser.gd")
const VariantCodec := preload("res://addons/godot_mcp_max/core/variant_codec.gd")
const NodeRules := preload("res://addons/godot_mcp_max/core/node_rules.gd")
const NodeReferences := preload("res://addons/godot_mcp_max/core/node_references.gd")
const AnimationData := preload("res://addons/godot_mcp_max/core/animation_data.gd")
const AnimationEdit := preload("res://addons/godot_mcp_max/core/animation_edit.gd")
const NodePropertyCommands := preload("res://addons/godot_mcp_max/commands/node_property_commands.gd")
const ResourceCommands := preload("res://addons/godot_mcp_max/commands/resource_commands.gd")
const LogBuffer := preload("res://addons/godot_mcp_max/core/log_buffer.gd")

## friendly type: [class, Godot version that has what the tool needs, kind,
## a method of the class the tool needs or ""]. aim needs a node target
## (BoneConstraint3D.set_reference_node, Godot 4.6); in Godot 4.5
## AimModifier3D can only aim at another bone.
const TYPES: Dictionary = {
	"two_bone": ["TwoBoneIK3D", "4.6", "two_bone"],
	"fabrik": ["FABRIK3D", "4.6", "chain"],
	"ccdik": ["CCDIK3D", "4.6", "chain"],
	"jacobian": ["JacobianIK3D", "4.6", "chain"],
	"spline": ["SplineIK3D", "4.6", "spline"],
	"look_at": ["LookAtModifier3D", "4.4", "look_at"],
	"aim": ["AimModifier3D", "4.6", "aim", "set_reference_node"],
	"skeleton_ik": ["SkeletonIK3D", "4.0", "skeleton_ik"],
}

var _log_buffer: LogBuffer = null


func _init(log_buffer: LogBuffer) -> void:
	_log_buffer = log_buffer


func register(router: CommandRouter) -> void:
	router.register("setup_ik_modifier", setup_ik_modifier)


## The friendly types whose class exists in this Godot.
static func available_types() -> Array:
	var out: Array = []
	for name: Variant in TYPES:
		if type_available(str(name)):
			out.append(str(name))
	return out


## True when this Godot has the class of the friendly type with what the tool
## needs of it.
static func type_available(type_name: String) -> bool:
	var entry: Array = TYPES[type_name]
	var class_text: String = entry[0]
	if not ClassDB.class_exists(class_text):
		return false
	return entry.size() < 4 or str(entry[3]).is_empty() or ClassDB.class_has_method(class_text, str(entry[3]))


## Bone indices from tip up to root (both included), or [] when tip is not
## below root.
static func _chain(skeleton: Skeleton3D, root_bone: int, tip_bone: int) -> Array:
	var out: Array = []
	var bone: int = tip_bone
	while bone >= 0:
		out.append(bone)
		if bone == root_bone:
			return out
		bone = skeleton.get_bone_parent(bone)
	return []


## Returns {"path", "class", "type", "skeleton", "bones", "target"?,
## "target_created"?, "pole"?, "created": true, "active", "warnings",
## "changes"} plus the edit fields.
func setup_ik_modifier(params: Dictionary) -> Variant:
	var skeleton_text: Variant = Params.required_string(params, "skeleton")
	if skeleton_text is Errors.McpError:
		return skeleton_text
	var type_param: Variant = Params.required_string(params, "type")
	if type_param is Errors.McpError:
		return type_param
	var type_name: String = str(type_param)
	if not TYPES.has(type_name):
		return Errors.invalid_params("type must be one of %s." % ", ".join(PackedStringArray(TYPES.keys())), "Types this Godot has: %s." % ", ".join(PackedStringArray(available_types())), {"allowed": TYPES.keys(), "available": available_types()})
	var entry: Array = TYPES[type_name]
	var class_text: String = entry[0]
	var kind: String = entry[2]
	if not type_available(type_name):
		var version: String = str(Engine.get_version_info()["string"])
		return Errors.make(
			Errors.UNSUPPORTED_VERSION,
			"%s (%s) needs Godot %s or newer; this editor is %s." % [type_name, class_text, str(entry[1]), version],
			"Types this Godot has: %s." % ", ".join(PackedStringArray(available_types())),
			{"type": type_name, "class": class_text, "min_godot": entry[1], "available": available_types()}
		)
	var name_param: Variant = Params.optional_string(params, "name", "")
	if name_param is Errors.McpError:
		return name_param
	var root_bone_param: Variant = Params.optional_string(params, "root_bone", "")
	if root_bone_param is Errors.McpError:
		return root_bone_param
	var middle_param: Variant = Params.optional_string(params, "middle_bone", "")
	if middle_param is Errors.McpError:
		return middle_param
	var tip_param: Variant = Params.required_string(params, "tip_bone")
	if tip_param is Errors.McpError:
		return tip_param
	var target_param: Variant = Params.optional_string(params, "target", "")
	if target_param is Errors.McpError:
		return target_param
	var pole_param: Variant = Params.optional_string(params, "pole", "")
	if pole_param is Errors.McpError:
		return pole_param
	var create_target: Variant = Params.optional_bool(params, "create_target", false)
	if create_target is Errors.McpError:
		return create_target
	var active: Variant = Params.optional_bool(params, "active", true)
	if active is Errors.McpError:
		return active
	var properties: Variant = params.get("properties")
	if properties != null and not properties is Dictionary:
		return Errors.invalid_params("properties must be an object of property names and values of the modifier.")
	if create_target == true and not str(target_param).is_empty():
		return Errors.invalid_params("Pass target (an existing node) or create_target: true, not both.")
	if not str(pole_param).is_empty() and kind != "two_bone":
		return Errors.invalid_params("pole goes with two_bone only; %s has no pole node." % type_name)
	if not str(middle_param).is_empty() and kind != "two_bone":
		return Errors.invalid_params("middle_bone goes with two_bone only.")
	if kind == "spline" and create_target == true:
		return Errors.invalid_params("spline follows a Path3D: pass target, the path of a Path3D node.")
	var target_scene: Variant = await SceneAccess.target(params, _log_buffer)
	if target_scene is Errors.McpError:
		return target_scene
	var info: Dictionary = target_scene
	var root: Node = info["root"]
	var resolved: Variant = SceneAccess.resolve(root, str(skeleton_text), "skeleton")
	if resolved is Errors.McpError:
		return resolved
	var skeleton_node: Node = resolved
	if not skeleton_node is Skeleton3D:
		return Errors.invalid_params("%s is a %s, not a Skeleton3D." % [SceneAccess.node_path(root, skeleton_node), skeleton_node.get_class()], "IK modifiers are children of a Skeleton3D.")
	var skeleton: Skeleton3D = skeleton_node
	var warnings: Array = []
	var tip: int = skeleton.find_bone(str(tip_param))
	if tip < 0:
		return AnimationData.bone_not_found(skeleton, str(tip_param), "tip_bone")
	var bones: Dictionary = {"tip": str(tip_param)}
	var root_index: int = -1
	var middle: int = -1
	if kind in ["two_bone", "chain", "spline", "skeleton_ik"]:
		if str(root_bone_param).is_empty():
			return Errors.invalid_params("%s needs root_bone: the first bone of the chain that ends at %s." % [type_name, str(tip_param)], "Bones of %s: %s." % [skeleton.name, ", ".join(PackedStringArray(AnimationData.bone_names(skeleton).slice(0, 60)))])
		root_index = skeleton.find_bone(str(root_bone_param))
		if root_index < 0:
			return AnimationData.bone_not_found(skeleton, str(root_bone_param), "root_bone")
		var chain: Array = _chain(skeleton, root_index, tip)
		if chain.size() < 2:
			return Errors.invalid_params(
				"%s is not below %s in the skeleton, so they do not make a chain." % [str(tip_param), str(root_bone_param)],
				"tip_bone must be a descendant of root_bone."
			)
		bones["root"] = str(root_bone_param)
		var chain_names: Array = chain.map(func(b: int) -> String: return skeleton.get_bone_name(b))
		chain_names.reverse()
		bones["chain"] = chain_names
		if kind == "two_bone":
			if not str(middle_param).is_empty():
				middle = skeleton.find_bone(str(middle_param))
				if middle < 0:
					return AnimationData.bone_not_found(skeleton, str(middle_param), "middle_bone")
				if not chain.has(middle) or middle == tip or middle == root_index:
					return Errors.invalid_params("middle_bone %s must lie between %s and %s." % [str(middle_param), str(root_bone_param), str(tip_param)])
			elif chain.size() == 3:
				middle = chain[1]
			else:
				return Errors.invalid_params(
					"The chain from %s to %s has %d bones; two_bone needs middle_bone to know which joint bends." % [str(root_bone_param), str(tip_param), chain.size()],
					"Pass middle_bone (one of %s), or use fabrik or ccdik for longer chains." % ", ".join(PackedStringArray(chain_names))
				)
			bones["middle"] = skeleton.get_bone_name(middle)
	elif not str(root_bone_param).is_empty():
		warnings.append("%s turns one bone (tip_bone); root_bone is not used." % type_name)
	var node_name: String = str(name_param)
	if node_name.is_empty():
		node_name = class_text
		var number: int = 2
		while skeleton.get_node_or_null(NodePath(node_name)) != null:
			node_name = "%s%d" % [class_text, number]
			number += 1
	else:
		var bad: Errors.McpError = NodeRules.check_node_name(node_name)
		if bad != null:
			return bad
		if skeleton.get_node_or_null(NodePath(node_name)) != null:
			return Errors.already_exists("%s already has a child named %s." % [skeleton.name, node_name], "Pick another name.", {"path": node_name})
	var modifier_path: NodePath = NodePath(str(skeleton.get_path()) + "/" + node_name)
	var edit: AnimationEdit = AnimationEdit.new(root)
	var target_node: Node = null
	var created_target: Node3D = null
	if not str(target_param).is_empty():
		var target_resolved: Variant = SceneAccess.resolve(root, str(target_param), "target")
		if target_resolved is Errors.McpError:
			return target_resolved
		target_node = target_resolved
		if kind == "spline" and not target_node is Path3D:
			return Errors.invalid_params("spline follows a Path3D; %s is a %s." % [str(target_param), target_node.get_class()])
		if kind != "spline" and not target_node is Node3D:
			return Errors.invalid_params("The target must be a Node3D; %s is a %s." % [str(target_param), target_node.get_class()])
	elif create_target == true:
		var parent: Node = skeleton.get_parent() if skeleton != root else skeleton
		created_target = Marker3D.new()
		var base_name: String = node_name + "Target"
		var target_name: String = base_name
		var n: int = 2
		while parent.get_node_or_null(NodePath(target_name)) != null:
			target_name = "%s%d" % [base_name, n]
			n += 1
		created_target.name = target_name
		var tip_global: Transform3D = skeleton.global_transform * skeleton.get_bone_global_pose(tip)
		created_target.transform = (parent as Node3D).global_transform.affine_inverse() * tip_global if parent is Node3D else tip_global
		target_node = created_target
	else:
		warnings.append("No target: the modifier does nothing until a target is set.")
	var pole_node: Node = null
	if not str(pole_param).is_empty():
		var pole_resolved: Variant = SceneAccess.resolve(root, str(pole_param), "pole")
		if pole_resolved is Errors.McpError:
			if created_target != null:
				created_target.free()
			return pole_resolved
		pole_node = pole_resolved
	# TwoBoneIK3D bends only toward a pole node (checked on Godot 4.7.2: with
	# pole_direction alone it leaves the chain as it is).
	var created_pole: Marker3D = null
	if kind == "two_bone" and pole_node == null:
		if create_target == true:
			var pole_parent: Node = skeleton.get_parent() if skeleton != root else skeleton
			created_pole = Marker3D.new()
			var pole_name: String = node_name + "Pole"
			var pole_number: int = 2
			while pole_parent.get_node_or_null(NodePath(pole_name)) != null or (created_target != null and str(created_target.name) == pole_name):
				pole_name = "%s%d" % [node_name + "Pole", pole_number]
				pole_number += 1
			created_pole.name = pole_name
			var middle_global: Transform3D = skeleton.global_transform * skeleton.get_bone_global_pose(middle)
			var root_global: Transform3D = skeleton.global_transform * skeleton.get_bone_global_pose(root_index)
			var reach: float = maxf(middle_global.origin.distance_to(root_global.origin), 0.1)
			var pole_global: Transform3D = Transform3D(Basis(), middle_global.origin + skeleton.global_transform.basis.z.normalized() * reach)
			created_pole.transform = (pole_parent as Node3D).global_transform.affine_inverse() * pole_global if pole_parent is Node3D else pole_global
			pole_node = created_pole
		else:
			warnings.append("TwoBoneIK3D bends the chain only toward a pole node: pass pole (a node on the side the middle joint should point to), or create_target: true to create one with the target.")
	var target_abs: NodePath = NodePath()
	if created_target != null:
		var parent_node: Node = skeleton.get_parent() if skeleton != root else skeleton
		target_abs = NodePath(str(parent_node.get_path()) + "/" + str(created_target.name))
	elif target_node != null:
		target_abs = target_node.get_path()
	var target_relative: NodePath = NodePath(NodeReferences.relative_path(modifier_path, target_abs)) if not target_abs.is_empty() else NodePath()
	var made: Object = ClassDB.instantiate(class_text)
	var modifier: SkeletonModifier3D = made
	modifier.name = node_name
	match kind:
		"two_bone", "chain", "spline":
			modifier.set("setting_count", 1)
			modifier.set("settings/0/root_bone_name", str(root_bone_param))
			modifier.set("settings/0/end_bone_name", str(tip_param))
			if kind == "two_bone":
				modifier.set("settings/0/middle_bone_name", skeleton.get_bone_name(middle))
				if created_pole != null:
					var pole_parent_node: Node = skeleton.get_parent() if skeleton != root else skeleton
					modifier.set("settings/0/pole_node", NodePath(NodeReferences.relative_path(modifier_path, NodePath(str(pole_parent_node.get_path()) + "/" + str(created_pole.name)))))
				elif pole_node != null:
					modifier.set("settings/0/pole_node", NodePath(NodeReferences.relative_path(modifier_path, pole_node.get_path())))
			if kind == "spline":
				modifier.set("settings/0/path_3d", target_relative)
			elif not target_relative.is_empty():
				modifier.set("settings/0/target_node", target_relative)
		"look_at":
			modifier.set("bone_name", str(tip_param))
			if not target_relative.is_empty():
				modifier.set("target_node", target_relative)
		"aim":
			modifier.set("setting_count", 1)
			modifier.set("settings/0/apply_bone_name", str(tip_param))
			modifier.set("settings/0/reference_type", 1)
			if not target_relative.is_empty():
				modifier.set("settings/0/reference_node", target_relative)
		"skeleton_ik":
			modifier.set("root_bone", StringName(str(root_bone_param)))
			modifier.set("tip_bone", StringName(str(tip_param)))
			if not target_relative.is_empty():
				modifier.set("target_node", target_relative)
			warnings.append("SkeletonIK3D is deprecated; it solves only while running: call start() on it from a script (two_bone, fabrik, ccdik and jacobian work without that on Godot 4.6+).")
	modifier.active = active == true
	var changes: Array = []
	if properties is Dictionary:
		var property_values: Dictionary = properties
		for key: Variant in property_values:
			var planned: Variant = NodePropertyCommands.plan_property(root, modifier, str(key), property_values[key], "properties.%s" % str(key))
			if planned is Errors.McpError:
				modifier.free()
				if created_target != null:
					created_target.free()
				if created_pole != null:
					created_pole.free()
				return planned
			var plan: Dictionary = planned
			ResourceCommands._apply(plan)
			changes.append({"property": str(key), "value": VariantCodec.encode(modifier.get_indexed(NodePath(str(key))))})
	var parent_for_created: Node = skeleton.get_parent() if skeleton != root else skeleton
	if created_target != null:
		edit.add_node(parent_for_created, created_target)
	if created_pole != null:
		edit.add_node(parent_for_created, created_pole)
	edit.add_node(skeleton, modifier)
	var fields: Variant = edit.commit("Add %s" % class_text)
	if fields is Errors.McpError:
		return fields
	var out: Dictionary = {
		"path": SceneAccess.node_path(root, modifier),
		"class": class_text,
		"type": type_name,
		"skeleton": SceneAccess.node_path(root, skeleton),
		"bones": bones,
		"created": true,
		"active": modifier.active,
		"warnings": warnings,
		"changes": changes,
	}
	if target_node != null:
		out["target"] = SceneAccess.node_path(root, target_node)
		out["target_path_from_modifier"] = str(target_relative)
	if created_target != null:
		out["target_created"] = true
	if pole_node != null:
		out["pole"] = SceneAccess.node_path(root, pole_node)
	if created_pole != null:
		out["pole_created"] = true
	if fields is Dictionary:
		var field_values: Dictionary = fields
		out.merge(field_values)
	var flags: Dictionary = info["flags"]
	out.merge(flags)
	return out
